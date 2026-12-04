-- =====================================================================
--  Zumi — 051: «забрать профиль» без письма + подтверждение почты потом
--
--  1) Агент по ссылке-приглашению: вписывает почту → «Confirm with WhatsApp» с номера из приглашения →
--     аккаунт создан, номер подтверждён, профиль и объявления — его. Одна страница, без писем.
--     (Если у этого номера уже есть аккаунт Zumi — профиль переходит в него.)
--  2) Почта подтверждается потом: в профиле карточка «Confirm your email» → письмо от Zumi →
--     ссылка → страница «Email confirmed». Пока не подтверждена — писем-уведомлений не шлём.
--  Ничего не удаляет, правила доступа (RLS) не меняются. Запускать после 050.
-- =====================================================================

alter table public.phone_login_codes add column if not exists purpose text not null default 'login';  -- login | claim
alter table public.profiles add column if not exists email_check_pending boolean not null default false;
alter table public.profiles add column if not exists email_checked_at timestamptz;

create table if not exists public.email_check_tokens (
  token_hash text primary key,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  email      text not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_at    timestamptz
);
alter table public.email_check_tokens enable row level security;   -- без политик: только через функции

-- ---------- 1. код: вход или «забрать профиль» ----------
drop function if exists public.start_phone_login(text);
create or replace function public.start_phone_login(p_via text default 'whatsapp', p_purpose text default 'login')
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_wa text := public._wa_verify_number();
  v_sms text := case when coalesce((select value from app_settings where key = 'phone_login_sms'), 'false') = 'true'
                     then public._sms_verify_number() end;
  v_code text;
  v_secret text := md5(gen_random_uuid()::text) || md5(gen_random_uuid()::text);
begin
  if v_wa is null and v_sms is null then raise exception 'FEATURE_OFF'; end if;
  if (select count(*) from phone_login_codes where created_at > now() - interval '1 hour') >= 300 then
    raise exception 'TOO_MANY_CODES';
  end if;
  delete from phone_login_codes where expires_at < now() - interval '1 day';
  v_code := public._new_phone_code();
  insert into phone_login_codes (code, secret_hash, via, expires_at, purpose)
  values (v_code, encode(sha256(convert_to(v_secret, 'UTF8')), 'hex'),
          case when p_via in ('whatsapp', 'sms') then p_via end, now() + interval '15 minutes',
          case when p_purpose = 'claim' then 'claim' else 'login' end);
  return jsonb_build_object('code', v_code, 'secret', v_secret, 'number', v_wa,
                            'sms_number', case when p_purpose = 'claim' then null else v_sms end);
end $$;
grant execute on function public.start_phone_login(text, text) to anon, authenticated;

-- общий приём кода: + «забрать профиль» (номер записываем, решает функция claim-signup)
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

  -- вход без пароля / «забрать профиль»
  select * into l from phone_login_codes where code = v_code;
  if l.code is null then return 'expired'; end if;
  if l.used_at is not null or l.result is not null or l.expires_at < now() then return 'expired'; end if;
  if p_channel = 'sms_in' and (l.purpose = 'claim'
      or coalesce((select value from app_settings where key = 'phone_login_sms'), 'false') <> 'true') then
    update phone_login_codes set result = 'sms_off', result_at = now() where code = v_code;
    return 'sms_off';
  end if;
  select id into v_user from profiles
   where phone_verified_at is not null and banned_at is null
     and public._norm_phone(phone) = public._norm_phone(v_phone)
   order by phone_verified_at desc limit 1;
  if l.purpose = 'claim' then
    update phone_login_codes set result = 'phone_ok', user_id = v_user, phone = v_phone, result_at = now()
     where code = v_code;
    return 'claim_ok';
  end if;
  if v_user is null then
    update phone_login_codes set result = 'no_account', phone = v_phone, result_at = now() where code = v_code;
    return 'no_account';
  end if;
  update phone_login_codes set result = 'ok', user_id = v_user, phone = v_phone, result_at = now() where code = v_code;
  return 'login_ok';
end $$;
revoke execute on function public._take_phone_code(text, text, text) from public, anon, authenticated;

-- ---------- 2. «забрать профиль» через WhatsApp (вызывает только функция claim-signup) ----------
-- проверка: приглашение живое, код подтверждён с номера из приглашения
create or replace function public.claim_signup_check(p_token text, p_code text, p_secret text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare i agent_invites%rowtype; l record;
begin
  select * into i from agent_invites where token_hash = public._invite_hash(p_token);
  if not found or i.cancelled_at is not null or i.claimed_at is not null then raise exception 'INVITE_NOT_FOUND'; end if;
  if i.expires_at < now() then raise exception 'INVITE_EXPIRED'; end if;
  select * into l from phone_login_codes
   where code = p_code and purpose = 'claim'
     and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex');
  if l.code is null or l.used_at is not null or l.result is distinct from 'phone_ok' or l.expires_at < now() then
    raise exception 'CODE_EXPIRED';
  end if;
  if public._norm_phone(l.phone) <> public._norm_phone(i.phone) then raise exception 'PHONE_MISMATCH'; end if;
  return jsonb_build_object('phone', l.phone, 'user_id', l.user_id, 'name', i.full_name, 'agency', i.agency_name,
                            'email', (select email from auth.users where id = l.user_id));
end $$;
revoke execute on function public.claim_signup_check(text, text, text) from public, anon, authenticated;
grant execute on function public.claim_signup_check(text, text, text) to service_role;

-- забрать профиль за пользователя (номер уже подтверждён через WhatsApp)
create or replace function public.claim_profile_as(p_user uuid, p_token text, p_phone text, p_code text,
                                                   p_new boolean default false)
returns int language plpgsql security definer set search_path = public, extensions as $$
declare i agent_invites%rowtype; me profiles%rowtype; v_n int;
begin
  select * into i from agent_invites where token_hash = public._invite_hash(p_token) for update;
  if not found or i.cancelled_at is not null or i.claimed_at is not null then raise exception 'INVITE_NOT_FOUND'; end if;
  if i.expires_at < now() then raise exception 'INVITE_EXPIRED'; end if;
  if public._norm_phone(p_phone) <> public._norm_phone(i.phone) then raise exception 'PHONE_MISMATCH'; end if;
  select * into me from profiles where id = p_user;
  if not found then raise exception 'USER_NOT_FOUND'; end if;
  if me.role = 'admin' then raise exception 'TEAM_ACCOUNT'; end if;
  if me.banned_at is not null then raise exception 'ACCOUNT_BLOCKED'; end if;
  if public._phone_taken(p_phone, p_user) then raise exception 'PHONE_TAKEN'; end if;

  update profiles
     set phone = p_phone, phone_verified_at = now(), phone_verify_channel = 'whatsapp',
         role = case when role in ('owner', 'seeker') then 'agent' else role end,
         full_name = coalesce(nullif(trim(full_name), ''), i.full_name),
         agency_name = coalesce(nullif(trim(agency_name), ''), i.agency_name),
         is_seeker = false,
         email_check_pending = email_check_pending or p_new
   where id = me.id;
  update properties
     set owner_id = me.id, listed_by = 'agent', invite_id = null,
         contact_phone = coalesce(nullif(contact_phone, ''), p_phone)
   where invite_id = i.id and status = 'prepared' and owner_id is null;
  get diagnostics v_n = row_count;
  update agent_invites set claimed_by = me.id, claimed_at = now(), token_hash = null where id = i.id;
  update phone_login_codes set used_at = now() where code = p_code;
  perform public._audit_sys('invite_claimed', 'invite', i.id::text, v_n || ' drafts → ' || me.id || ' (whatsapp)');
  return v_n;
end $$;
revoke execute on function public.claim_profile_as(uuid, text, text, text, boolean) from public, anon, authenticated;
grant execute on function public.claim_profile_as(uuid, text, text, text, boolean) to service_role;

-- ---------- 3. подтверждение почты потом ----------
create or replace function public.my_email_check()
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('pending', coalesce(p.email_check_pending, false), 'email', u.email)
    from profiles p join auth.users u on u.id = p.id where p.id = auth.uid();
$$;
grant execute on function public.my_email_check() to authenticated;

-- новый токен (только функция email-verify): ответ — сам токен, в базе — его хеш
create or replace function public.email_check_new(p_user uuid)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare v_token text := md5(gen_random_uuid()::text) || md5(gen_random_uuid()::text); v_email text;
begin
  select email into v_email from auth.users where id = p_user;
  if v_email is null then raise exception 'USER_NOT_FOUND'; end if;
  if (select count(*) from email_check_tokens where user_id = p_user and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'TOO_MANY_CODES';
  end if;
  insert into email_check_tokens (token_hash, user_id, email, expires_at)
  values (encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), p_user, v_email, now() + interval '3 days');
  return jsonb_build_object('token', v_token, 'email', v_email,
    'name', coalesce(nullif(trim((select full_name from profiles where id = p_user)), ''), 'there'));
end $$;
revoke execute on function public.email_check_new(uuid) from public, anon, authenticated;
grant execute on function public.email_check_new(uuid) to service_role;

-- ссылка из письма: zumihome.com/?verify_email=<токен> → «Email confirmed»
create or replace function public.confirm_email_check(p_token text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare t record;
begin
  select * into t from email_check_tokens
   where token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex');
  if t.token_hash is null then return 'invalid'; end if;
  if t.used_at is not null then return 'ok'; end if;   -- уже подтверждена — тоже «готово»
  if t.expires_at < now() then return 'expired'; end if;
  if (select email from auth.users where id = t.user_id) is distinct from t.email then return 'invalid'; end if;
  update email_check_tokens set used_at = now() where token_hash = t.token_hash;
  update profiles set email_check_pending = false, email_checked_at = now() where id = t.user_id;
  return 'ok';
end $$;
grant execute on function public.confirm_email_check(text) to anon, authenticated;

-- пока почта не подтверждена — писем-уведомлений не шлём (вдруг адрес с ошибкой)
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.email_due(int)'::regprocedure) into v_src;
  if v_src is null or position('email_check_pending' in v_src) > 0 then return; end if;
  v_src := replace(v_src, '     where p.email_alerts_off_at is null',
                          '     where p.email_alerts_off_at is null and not p.email_check_pending');
  if position('email_check_pending' in v_src) = 0 then
    raise notice 'email_due: layout changed — unconfirmed emails still get alerts';
    return;
  end if;
  execute v_src;
end $mig$;

-- -- проверка
select to_regprocedure('public.claim_profile_as(uuid,text,text,text,boolean)') is not null as claim_ok,
       to_regprocedure('public.confirm_email_check(text)') is not null as email_ok,
       position('email_check_pending' in pg_get_functiondef('public.email_due(int)'::regprocedure)) > 0 as alerts_ok;
