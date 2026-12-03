-- =====================================================================
--  Zumi — 048: подтверждение номера по SMS (человек сам отправляет SMS на номер Zumi)
--
--  Как работает (так же, как WhatsApp в 027):
--   1. «Confirm by SMS» → сервер выдаёт одноразовый код (15 минут);
--   2. телефон открывает SMS «Zumi code 123456» на номер Zumi — человек нажимает «Отправить»;
--   3. Android-телефон Zumi с приложением-пересыльщиком передаёт SMS в функцию sms-webhook
--      (с секретным ключом) → confirm_sms_code(): номер, С КОТОРОГО пришло SMS, подтверждён.
--   Для Zumi бесплатно (входящие SMS), компания и регистрация имени отправителя не нужны.
--  Номер Zumi для SMS: настройка sms_verify_number (пусто — выключено, кнопки SMS не видно).
--  «Забрать профиль» (045) — только с номером, подтверждённым через WhatsApp
--  (SMS-номер отправителя теоретически можно подделать).
--  Ничего не удаляет, правила доступа (RLS) не меняются.
-- =====================================================================

insert into public.app_settings (key, value) values ('sms_verify_number', ''), ('sms_last_received', '')
on conflict (key) do nothing;

create or replace function public._sms_verify_number()
returns text language sql stable security definer set search_path = public, extensions as $$
  select nullif(regexp_replace(coalesce((select value from app_settings where key = 'sms_verify_number'), ''),
                               '[^0-9]', '', 'g'), '');
$$;

-- новый способ подтверждения в профиле: 'sms_in' — человек сам прислал SMS
do $$
declare c text;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.profiles'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%phone_verify_channel%'
  loop
    execute format('alter table public.profiles drop constraint %I', c);
  end loop;
  alter table public.profiles add constraint profiles_phone_verify_channel_check
    check (phone_verify_channel in ('whatsapp', 'sms', 'sms_in'));
end $$;

-- шаг 1: код для подтверждения (WhatsApp или SMS — один и тот же код, тот же предел)
create or replace function public.start_phone_code()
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
  loop
    v_code := lpad((floor(random() * 1000000))::int::text, 6, '0');
    exit when not exists (select 1 from wa_verify_codes where code = v_code);
  end loop;
  insert into wa_verify_codes (code, user_id, expires_at) values (v_code, uid, now() + interval '15 minutes');
  return jsonb_build_object('code', v_code, 'number', v_wa, 'sms_number', v_sms);
end $$;
revoke execute on function public.start_phone_code() from public, anon;
grant execute on function public.start_phone_code() to authenticated;

-- шаг 2: пришло SMS (вызывает только функция sms-webhook с ключом сервиса)
create or replace function public.confirm_sms_code(p_text text, p_from text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  v_code text := substring(coalesce(p_text, '') from '(\d{6})');
  v_digits text := regexp_replace(coalesce(p_from, ''), '[^0-9]', '', 'g');
  v_phone text;
  c record;
begin
  update app_settings set value = now()::text where key = 'sms_last_received';
  -- 0971234567 → +260971234567 (номер может прийти без кода страны)
  if v_digits like '0%' and length(v_digits) = 10 then v_digits := '260' || substring(v_digits from 2); end if;
  v_phone := '+' || v_digits;
  if v_code is null or length(v_phone) < 10 then return 'unknown'; end if;
  select * into c from wa_verify_codes where code = v_code;
  if c is null or c.used_at is not null or c.expires_at < now() then return 'expired'; end if;
  if public._phone_taken(v_phone, c.user_id) then return 'taken'; end if;
  update wa_verify_codes set used_at = now() where code = v_code;
  update profiles set phone = v_phone, phone_verified_at = now(), phone_verify_channel = 'sms_in'
   where id = c.user_id;
  return 'ok';
end $$;
revoke execute on function public.confirm_sms_code(text, text) from public, anon, authenticated;
grant execute on function public.confirm_sms_code(text, text) to service_role;

-- приложение узнаёт номер Zumi для SMS (кнопка «Confirm by SMS» видна, только если он задан)
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.app_flags()'::regprocedure) into v_src;
  if position('sms_verify' in v_src) > 0 then return; end if;
  v_src := replace(v_src, '''personalize'', public.personalize_on())',
                          '''personalize'', public.personalize_on(), ''sms_verify'', public._sms_verify_number())');
  if position('sms_verify' in v_src) = 0 then
    raise notice 'app_flags: layout changed — SMS button stays hidden';
    return;
  end if;
  execute v_src;
end $mig$;

-- «забрать профиль»: номер должен быть подтверждён через WhatsApp (или тестовым кодом), не входящим SMS
create or replace function public.claim_profile(p_token text)
returns int language plpgsql security definer set search_path = public, extensions as $$
declare i agent_invites%rowtype; me profiles%rowtype; v_n int;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
  select * into i from agent_invites where token_hash = public._invite_hash(p_token) for update;
  if not found or i.cancelled_at is not null or i.claimed_at is not null then raise exception 'INVITE_NOT_FOUND'; end if;
  if i.expires_at < now() then raise exception 'INVITE_EXPIRED'; end if;
  select * into me from profiles where id = auth.uid();
  if me.role = 'admin' then raise exception 'TEAM_ACCOUNT'; end if;
  if me.banned_at is not null then raise exception 'ACCOUNT_BLOCKED'; end if;
  -- телефон подтверждён кодом и совпадает с приглашением
  if me.phone_verified_at is null then raise exception 'PHONE_REQUIRED'; end if;
  if public._norm_phone(me.phone) <> public._norm_phone(i.phone) then raise exception 'PHONE_MISMATCH'; end if;
  -- 048: номер, подтверждённый входящим SMS, — ещё раз через WhatsApp
  if me.phone_verify_channel = 'sms_in' then raise exception 'PHONE_VIA_WHATSAPP'; end if;

  update profiles
     set role = case when role = 'owner' then 'agent' else role end,
         full_name = coalesce(nullif(trim(full_name), ''), i.full_name),
         agency_name = coalesce(nullif(trim(agency_name), ''), i.agency_name),
         is_seeker = false
   where id = me.id;
  update properties
     set owner_id = me.id, listed_by = 'agent', invite_id = null,
         contact_phone = coalesce(nullif(contact_phone, ''), me.phone)
   where invite_id = i.id and status = 'prepared' and owner_id is null;
  get diagnostics v_n = row_count;
  update agent_invites set claimed_by = me.id, claimed_at = now(), token_hash = null where id = i.id;
  perform public._audit_sys('invite_claimed', 'invite', i.id::text, v_n || ' drafts → ' || me.id);
  return v_n;
end $$;
grant execute on function public.claim_profile(text) to authenticated;

-- -- проверка
select to_regprocedure('public.confirm_sms_code(text,text)') is not null as sms_ok,
       position('sms_verify' in pg_get_functiondef('public.app_flags()'::regprocedure)) > 0 as flags_ok,
       position('PHONE_VIA_WHATSAPP' in pg_get_functiondef('public.claim_profile(text)'::regprocedure)) > 0 as claim_ok;
