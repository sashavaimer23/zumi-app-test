-- =====================================================================
--  Zumi — 052: простая регистрация
--
--  1) Регистрация без ожидания письма: человек сразу входит, почту подтверждает потом
--     (карточка «Confirm your email» в профиле). Новые аккаунты «почта + пароль» помечаются
--     «почта не подтверждена» — пока не нажмёт ссылку, 3 номера в день не открываются и писем не шлём.
--     Если в Supabase подтверждение почты ещё включено — после ссылки Supabase отметка снимается сама.
--  2) Регистрация через WhatsApp без пароля (хозяева и агенты): почта + одно сообщение в WhatsApp →
--     аккаунт создан, номер сразу подтверждён (делает функция claim-signup, режим signup).
--  3) Счётчик шагов регистрации — видно, где люди бросают (signup_report()).
--  Ничего не удаляет, правила доступа (RLS) не меняются. Запускать после 051.
-- =====================================================================

-- ---------- 1. почта потом ----------
-- новый аккаунт «почта + пароль» (не Google) → почта пока не подтверждена нами
create or replace function public.email_check_on_signup()
returns trigger language plpgsql security definer set search_path = public, extensions as $$
declare v_provider text := coalesce(to_jsonb(new) -> 'raw_app_meta_data' ->> 'provider', 'email');
begin
  if v_provider = 'email' then
    update profiles set email_check_pending = true where id = new.id and email_checked_at is null;
  end if;
  return new;
end $$;
-- имя на «zz_» — срабатывает после создания профиля (on_auth_user_created)
drop trigger if exists zz_email_check_on_signup on auth.users;
create trigger zz_email_check_on_signup after insert on auth.users
  for each row execute function public.email_check_on_signup();

-- человек нажал ссылку из письма Supabase → почта подтверждена
create or replace function public.email_check_on_confirm()
returns trigger language plpgsql security definer set search_path = public, extensions as $$
begin
  if old.email_confirmed_at is null and new.email_confirmed_at is not null then
    update profiles set email_check_pending = false, email_checked_at = coalesce(email_checked_at, now())
     where id = new.id and email_check_pending;
  end if;
  return new;
end $$;
drop trigger if exists zz_email_check_on_confirm on auth.users;
create trigger zz_email_check_on_confirm after update of email_confirmed_at on auth.users
  for each row execute function public.email_check_on_confirm();

-- 3 номера в день — только с подтверждённой почтой (наша отметка, а не автоподтверждение Supabase)
create or replace function public._reveal_allowance(uid uuid)
returns int language sql stable security definer set search_path = public, extensions as $$
  select case
    when exists (select 1 from profiles where id = uid and phone_verified_at is not null) then 15
    when exists (select 1 from auth.users u join profiles p on p.id = u.id
                  where u.id = uid and u.email_confirmed_at is not null and not p.email_check_pending) then 3
    else 0 end;
$$;
revoke execute on function public._reveal_allowance(uuid) from public, anon, authenticated;

-- ---------- 2. регистрация через WhatsApp ----------
drop function if exists public.start_phone_login(text, text);
create or replace function public.start_phone_login(p_via text default 'whatsapp', p_purpose text default 'login')
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_wa text := public._wa_verify_number();
  v_sms text := case when coalesce((select value from app_settings where key = 'phone_login_sms'), 'false') = 'true'
                     then public._sms_verify_number() end;
  v_purpose text := case when p_purpose in ('claim', 'signup') then p_purpose else 'login' end;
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
          case when p_via in ('whatsapp', 'sms') then p_via end, now() + interval '15 minutes', v_purpose);
  return jsonb_build_object('code', v_code, 'secret', v_secret, 'number', v_wa,
                            'sms_number', case when v_purpose = 'login' then v_sms end);
end $$;
grant execute on function public.start_phone_login(text, text) to anon, authenticated;

-- общий приём кода: + регистрация (как «забрать профиль»: номер записываем, решает функция claim-signup)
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

  -- вход без пароля / «забрать профиль» / регистрация
  select * into l from phone_login_codes where code = v_code;
  if l.code is null then return 'expired'; end if;
  if l.used_at is not null or l.result is not null or l.expires_at < now() then return 'expired'; end if;
  if p_channel = 'sms_in' and (l.purpose in ('claim', 'signup')
      or coalesce((select value from app_settings where key = 'phone_login_sms'), 'false') <> 'true') then
    update phone_login_codes set result = 'sms_off', result_at = now() where code = v_code;
    return 'sms_off';
  end if;
  select id into v_user from profiles
   where phone_verified_at is not null and banned_at is null
     and public._norm_phone(phone) = public._norm_phone(v_phone)
   order by phone_verified_at desc limit 1;
  if l.purpose in ('claim', 'signup') then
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

-- проверка (только функция claim-signup): номер подтверждён через WhatsApp для регистрации
create or replace function public.phone_signup_check(p_code text, p_secret text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare l record;
begin
  select * into l from phone_login_codes
   where code = p_code and purpose = 'signup'
     and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex');
  if l.code is null or l.used_at is not null or l.result is distinct from 'phone_ok' or l.expires_at < now() then
    raise exception 'CODE_EXPIRED';
  end if;
  return jsonb_build_object('phone', l.phone, 'user_id', l.user_id,
                            'email', (select email from auth.users where id = l.user_id));
end $$;
revoke execute on function public.phone_signup_check(text, text) from public, anon, authenticated;
grant execute on function public.phone_signup_check(text, text) to service_role;

-- новый аккаунт создан функцией → номер подтверждён, почта — потом
create or replace function public.phone_signup_finish(p_user uuid, p_phone text, p_code text)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from phone_login_codes where code = p_code and purpose = 'signup' and used_at is null
                   and result = 'phone_ok' and public._norm_phone(phone) = public._norm_phone(p_phone)) then
    raise exception 'CODE_EXPIRED';
  end if;
  if public._phone_taken(p_phone, p_user) then raise exception 'PHONE_TAKEN'; end if;
  update profiles
     set phone = p_phone, phone_verified_at = now(), phone_verify_channel = 'whatsapp',
         email_check_pending = email_checked_at is null
   where id = p_user;
  update agencies set phone = coalesce(nullif(phone, ''), p_phone) where owner_id = p_user;
  update phone_login_codes set used_at = now(), user_id = p_user where code = p_code;
end $$;
revoke execute on function public.phone_signup_finish(uuid, text, text) from public, anon, authenticated;
grant execute on function public.phone_signup_finish(uuid, text, text) to service_role;

-- вход в уже существующий аккаунт этого номера (номер доказан сообщением) — код одноразовый
create or replace function public.phone_signup_use(p_code text)
returns void language sql security definer set search_path = public, extensions as $$
  update phone_login_codes set used_at = now() where code = p_code and purpose = 'signup';
$$;
revoke execute on function public.phone_signup_use(text) from public, anon, authenticated;
grant execute on function public.phone_signup_use(text) to service_role;

-- ---------- 3. шаги регистрации ----------
create or replace function public._click_label(p_kind text)
returns text language sql immutable as $$
  select case p_kind
    when 'web_agent_wa'      then 'Website · agent page: WhatsApp'
    when 'web_agent_call'    then 'Website · agent page: Call'
    when 'web_listing_app'   then 'Website · listing: Contact on Zumi'
    when 'app_whatsapp'      then 'App · listing: WhatsApp'
    when 'app_call'          then 'App · listing: Call'
    when 'app_show_number'   then 'App · listing: Show number'
    when 'app_chat'          then 'App · listing: Message (chat)'
    when 'app_agent_whatsapp' then 'App · agent profile: WhatsApp'
    when 'app_share_listing' then 'App · Share listing'
    when 'app_share_catalog' then 'App · Share my catalogue'
    when 'app_post_start'    then 'App · Post a listing (opened)'
    -- 052: регистрация по шагам
    when 'app_signup_open'      then 'Sign-up 1 · opened'
    when 'app_signup_role'      then 'Sign-up 2 · chose who they are'
    when 'app_signup_submit'    then 'Sign-up 3 · pressed Create account'
    when 'app_signup_wa_start'  then 'Sign-up 3 · pressed Sign up with WhatsApp'
    when 'app_signup_google'    then 'Sign-up 3 · pressed Google'
    when 'app_signup_done'      then 'Sign-up 4 · account created'
    when 'app_signup_phone_ok'  then 'Sign-up 5 · phone confirmed'
    when 'app_signup_phone_skip' then 'Sign-up 5 · phone skipped (later)'
    when 'app_signup_error'     then 'Sign-up · error shown'
  end;
$$;

-- воронка регистрации: SQL Editor → select * from signup_report();
create or replace function public.signup_report(p_days int default 30)
returns table (step text, times bigint, people bigint, last_7_days bigint)
language sql stable security definer set search_path = public, extensions as $$
  select public._click_label(c.kind), sum(c.n), sum(c.people),
         coalesce(sum(c.n) filter (where c.day > current_date - 7), 0)
    from click_stats c
   where (public.is_admin() or session_user = 'postgres')
     and c.kind like 'app_signup_%'
     and c.day > current_date - greatest(1, least(coalesce(p_days, 30), 365))
   group by c.kind
   order by public._click_label(c.kind);
$$;
revoke execute on function public.signup_report(int) from public, anon;
grant execute on function public.signup_report(int) to authenticated;

-- -- проверка
select to_regprocedure('public.phone_signup_check(text,text)') is not null as signup_ok,
       exists (select 1 from pg_trigger where tgname = 'zz_email_check_on_signup') as email_later_ok,
       public._click_label('app_signup_done') is not null as funnel_ok;
