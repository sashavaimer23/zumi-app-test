-- =====================================================================
--  Zumi — 050: подтверждение номера — понятные ответы + вход по номеру (WhatsApp)
--
--  1) Экран подтверждения больше не ждёт бесконечно: сервер записывает, чем закончилось
--     (подтверждён / номер уже занят другим аккаунтом / код не подошёл) → phone_code_status().
--  2) Команде письмо, если люди выбирают SMS, а телефон Zumi с пересыльщиком молчит больше 30 минут.
--  3) Вход без пароля: «Sign in with WhatsApp» — человек отправляет код со своего номера,
--     сервер находит аккаунт, где этот номер уже подтверждён, и впускает (через функцию phone-login).
--     Вход по SMS выключен (номер отправителя SMS теоретически можно подделать):
--     включить — update app_settings set value = 'true' where key = 'phone_login_sms';
--  Ничего не удаляет, правила доступа (RLS) не меняются.
-- =====================================================================

insert into public.app_settings (key, value) values ('phone_login_sms', 'false') on conflict (key) do nothing;

alter table public.wa_verify_codes add column if not exists via text;          -- whatsapp | sms
alter table public.wa_verify_codes add column if not exists result text;       -- ok | taken | expired
alter table public.wa_verify_codes add column if not exists result_at timestamptz;

-- коды для входа без пароля (человек ещё не вошёл — поэтому отдельно, с секретом)
create table if not exists public.phone_login_codes (
  code        text primary key,
  secret_hash text not null,
  via         text,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  user_id     uuid references public.profiles(id) on delete cascade,
  phone       text,
  result      text,          -- ok | no_account | expired
  result_at   timestamptz,
  used_at     timestamptz
);
alter table public.phone_login_codes enable row level security;   -- без политик: только через функции

create or replace function public._new_phone_code()
returns text language plpgsql volatile security definer set search_path = public, extensions as $$
declare v text;
begin
  loop
    v := lpad((floor(random() * 1000000))::int::text, 6, '0');
    exit when not exists (select 1 from wa_verify_codes where code = v)
          and not exists (select 1 from phone_login_codes where code = v);
  end loop;
  return v;
end $$;
revoke execute on function public._new_phone_code() from public, anon, authenticated;

-- ---------- 1. код для подтверждения: теперь знаем, куда человек его отправляет ----------
drop function if exists public.start_phone_code();
create or replace function public.start_phone_code(p_via text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  uid uuid := auth.uid();
  v_wa text := public._wa_verify_number();
  v_sms text := public._sms_verify_number();
  v_code text;
begin
  if uid is null then raise exception 'AUTH'; end if;
  if v_wa is null and v_sms is null then raise exception 'FEATURE_OFF'; end if;
  if exists (select 1 from profiles where id = uid and banned_at is not null) then raise exception 'ACCOUNT_BLOCKED'; end if;
  if (select count(*) from wa_verify_codes where user_id = uid and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'TOO_MANY_CODES';
  end if;
  delete from wa_verify_codes where (user_id = uid and used_at is null) or expires_at < now() - interval '1 day';
  v_code := public._new_phone_code();
  insert into wa_verify_codes (code, user_id, expires_at, via)
  values (v_code, uid, now() + interval '15 minutes', case when p_via in ('whatsapp', 'sms') then p_via end);
  return jsonb_build_object('code', v_code, 'number', v_wa, 'sms_number', v_sms);
end $$;
revoke execute on function public.start_phone_code(text) from public, anon;
grant execute on function public.start_phone_code(text) to authenticated;

-- чем закончилось (экран подтверждения спрашивает каждые 2 секунды)
create or replace function public.phone_code_status(p_code text)
returns text language sql stable security definer set search_path = public, extensions as $$
  select case
    when c.code is null then 'expired'
    when c.result is not null then c.result
    when c.used_at is not null then 'ok'
    when c.expires_at < now() then 'expired'
    else 'waiting' end
    from (select 1) one
    left join wa_verify_codes c on c.code = p_code and c.user_id = auth.uid();
$$;
grant execute on function public.phone_code_status(text) to authenticated;

-- ---------- 2. общий приём кода (WhatsApp и SMS): подтверждение или вход ----------
create or replace function public._take_phone_code(p_text text, p_from text, p_channel text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  v_code text := substring(coalesce(p_text, '') from '(\d{6})');
  v_digits text := regexp_replace(coalesce(p_from, ''), '[^0-9]', '', 'g');
  v_phone text;
  c record;
  l record;
  v_user uuid;
begin
  if v_digits like '0%' and length(v_digits) = 10 then v_digits := '260' || substring(v_digits from 2); end if;
  v_phone := '+' || v_digits;
  if v_code is null or length(v_phone) < 10 then return 'unknown'; end if;

  -- подтверждение номера в своём аккаунте
  select * into c from wa_verify_codes where code = v_code;
  if c.code is not null then
    if c.used_at is not null or c.expires_at < now() then
      update wa_verify_codes set result = coalesce(result, 'expired'), result_at = coalesce(result_at, now())
       where code = v_code and used_at is null;
      return 'expired';
    end if;
    if public._phone_taken(v_phone, c.user_id) then
      update wa_verify_codes set result = 'taken', result_at = now() where code = v_code;
      return 'taken';
    end if;
    update wa_verify_codes set used_at = now(), result = 'ok', result_at = now() where code = v_code;
    update profiles set phone = v_phone, phone_verified_at = now(), phone_verify_channel = p_channel
     where id = c.user_id;
    return 'ok';
  end if;

  -- вход без пароля
  select * into l from phone_login_codes where code = v_code;
  if l.code is null then return 'expired'; end if;
  if l.used_at is not null or l.result is not null or l.expires_at < now() then return 'expired'; end if;
  if p_channel = 'sms_in' and coalesce((select value from app_settings where key = 'phone_login_sms'), 'false') <> 'true' then
    update phone_login_codes set result = 'sms_off', result_at = now() where code = v_code;
    return 'sms_off';
  end if;
  select id into v_user from profiles
   where phone_verified_at is not null and banned_at is null
     and public._norm_phone(phone) = public._norm_phone(v_phone)
   order by phone_verified_at desc limit 1;
  if v_user is null then
    update phone_login_codes set result = 'no_account', phone = v_phone, result_at = now() where code = v_code;
    return 'no_account';
  end if;
  update phone_login_codes set result = 'ok', user_id = v_user, phone = v_phone, result_at = now() where code = v_code;
  return 'login_ok';
end $$;
revoke execute on function public._take_phone_code(text, text, text) from public, anon, authenticated;

create or replace function public.confirm_whatsapp_code(p_text text, p_from text)
returns text language plpgsql security definer set search_path = public, extensions as $$
begin
  return public._take_phone_code(p_text, p_from, 'whatsapp');
end $$;
revoke execute on function public.confirm_whatsapp_code(text, text) from public, anon, authenticated;
grant execute on function public.confirm_whatsapp_code(text, text) to service_role;

create or replace function public.confirm_sms_code(p_text text, p_from text)
returns text language plpgsql security definer set search_path = public, extensions as $$
begin
  update app_settings set value = now()::text where key = 'sms_last_received';
  return public._take_phone_code(p_text, p_from, 'sms_in');
end $$;
revoke execute on function public.confirm_sms_code(text, text) from public, anon, authenticated;
grant execute on function public.confirm_sms_code(text, text) to service_role;

-- ---------- 3. вход без пароля ----------
-- шаг 1 (ещё не вошёл): код + секрет (секрет знает только этот браузер)
create or replace function public.start_phone_login(p_via text default 'whatsapp')
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_wa text := public._wa_verify_number();
  v_sms text := case when coalesce((select value from app_settings where key = 'phone_login_sms'), 'false') = 'true'
                     then public._sms_verify_number() end;
  v_code text;
  v_secret text := md5(gen_random_uuid()::text) || md5(gen_random_uuid()::text);
begin
  if v_wa is null and v_sms is null then raise exception 'FEATURE_OFF'; end if;
  -- на весь сайт — не больше 300 попыток входа в час (защита от перебора)
  if (select count(*) from phone_login_codes where created_at > now() - interval '1 hour') >= 300 then
    raise exception 'TOO_MANY_CODES';
  end if;
  delete from phone_login_codes where expires_at < now() - interval '1 day';
  v_code := public._new_phone_code();
  insert into phone_login_codes (code, secret_hash, via, expires_at)
  values (v_code, encode(sha256(convert_to(v_secret, 'UTF8')), 'hex'),
          case when p_via in ('whatsapp', 'sms') then p_via end, now() + interval '10 minutes');
  return jsonb_build_object('code', v_code, 'secret', v_secret, 'number', v_wa, 'sms_number', v_sms);
end $$;
grant execute on function public.start_phone_login(text) to anon, authenticated;

-- шаг 2: чем закончилось (waiting | ok | no_account | sms_off | expired)
create or replace function public.phone_login_status(p_code text, p_secret text)
returns text language sql stable security definer set search_path = public, extensions as $$
  select case
    when l.code is null then 'expired'
    when l.used_at is not null then 'expired'
    when l.result is not null then l.result
    when l.expires_at < now() then 'expired'
    else 'waiting' end
    from (select 1) one
    left join phone_login_codes l
      on l.code = p_code and l.secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex');
$$;
grant execute on function public.phone_login_status(text, text) to anon, authenticated;

-- шаг 3 (только функция phone-login с ключом сервиса): одноразово отдать почту аккаунта для входа
create or replace function public.phone_login_take(p_code text, p_secret text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare l record; v_email text;
begin
  select * into l from phone_login_codes
   where code = p_code and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex')
   for update;
  if l.code is null or l.used_at is not null or l.result is distinct from 'ok' or l.user_id is null
     or l.expires_at < now() then
    return null;
  end if;
  update phone_login_codes set used_at = now() where code = p_code;
  select u.email into v_email from auth.users u join profiles p on p.id = u.id
   where u.id = l.user_id and p.banned_at is null;
  if v_email is not null then
    perform public._audit_sys('phone_login', 'user', l.user_id::text, coalesce(l.via, 'whatsapp'));
  end if;
  return v_email;
end $$;
revoke execute on function public.phone_login_take(text, text) from public, anon, authenticated;
grant execute on function public.phone_login_take(text, text) to service_role;

-- ---------- 5. приложение знает, включён ли тестовый код 123456 (кнопка «код по SMS» только в тестовом режиме) ----------
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.app_flags()'::regprocedure) into v_src;
  if position('otp_test' in v_src) > 0 then return; end if;
  v_src := replace(v_src, '''sms_verify'', public._sms_verify_number())',
    '''sms_verify'', public._sms_verify_number(), ''otp_test'', coalesce((select value from app_settings where key = ''otp_test_mode''), ''true'') = ''true'')');
  if position('otp_test' in v_src) = 0 then
    raise notice 'app_flags: layout changed — test button stays as before';
    return;
  end if;
  execute v_src;
end $mig$;

-- ---------- 4. письмо команде: SMS выбирают, а телефон Zumi молчит ----------
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.email_due(int)'::regprocedure) into v_src;
  if v_src is null or position('sms_silent' in v_src) > 0 then return; end if;
  v_src := replace(v_src, '  allx as (',
'  sms_silent as (
    select t.id as user_id, ''sms_silent''::text as kind, t.id as ref_id, 0 as prio,
           jsonb_build_object(''waiting'', w.n, ''since'', to_char(w.first_at at time zone ''Africa/Lusaka'', ''HH24:MI'')) as data
      from (select count(*)::int as n, min(c.created_at) as first_at from wa_verify_codes c
             where c.via = ''sms'' and c.used_at is null and c.result is null
               and c.created_at between now() - interval ''2 hours'' and now() - interval ''30 minutes'') w
      join profiles t on t.role = ''admin'' and coalesce(t.team_level, ''owner'') = ''owner''
     where w.n > 0
       and coalesce(nullif((select value from app_settings where key = ''sms_last_received''), '''')::timestamptz,
                    ''-infinity''::timestamptz) < w.first_at
       and not exists (select 1 from email_log l
                        where l.user_id = t.id and l.kind = ''sms_silent'' and l.sent_at > now() - interval ''6 hours'')
  ),
  allx as (');
  v_src := replace(v_src, 'union all select * from team_drafts', 'union all select * from team_drafts union all select * from sms_silent');
  if position('select * from sms_silent' in v_src) = 0 then
    raise notice 'email_due: layout changed — SMS alert not added (everything else works)';
    return;
  end if;
  execute v_src;
end $mig$;

-- -- проверка
select to_regprocedure('public.phone_code_status(text)') is not null as status_ok,
       to_regprocedure('public.start_phone_login(text)') is not null as login_ok,
       position('sms_silent' in pg_get_functiondef('public.email_due(int)'::regprocedure)) > 0 as alert_ok;
