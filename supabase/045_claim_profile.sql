-- =====================================================================
--  Zumi — 045: «Забрать профиль» — подключение агента под ключ
--  Запускать после 044.
--
--  1. Команда (Admin → New accounts → «Prepare a profile for an agent») вводит имя, агентство, телефон
--     агента и готовит объявления-черновики (форма или таблица CSV). Профиль ещё ничей:
--     черновики без владельца, публично не видны.
--  2. Система выдаёт одноразовую ссылку zumihome.com/?claim=… на 7 дней. В базе хранится только
--     хеш ссылки (sha256), саму ссылку видит только тот, кто её создал, один раз.
--  3. Агент открывает ссылку, входит или регистрируется и подтверждает телефон кодом.
--     Номер должен совпасть с номером из приглашения — иначе забрать нельзя.
--  4. Профиль (имя, агентство) и черновики переходят агенту; публикует он сам (044).
--  5. Неиспользованные приглашения и их черновики удаляются через 30 дней.
--  Команда никогда не входит в аккаунт агента и не знает его пароль.
--  Правила доступа (RLS) не меняются, ничего существующего не удаляется.
-- =====================================================================

-- номер → только цифры с кодом страны (0971234567 → 260971234567)
create or replace function public._norm_phone(p text)
returns text language sql immutable as $$
  select case
           when d like '00%' then substr(d, 3)
           when d like '0%' and length(d) = 10 then '260' || substr(d, 2)
           else d end
    from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') as d) x;
$$;

create or replace function public._invite_hash(p_token text)
returns text language sql immutable as $$
  select encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex');
$$;

create or replace function public._new_invite_token()
returns text language sql volatile as $$
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
$$;

create index if not exists agent_invites_phone_idx on public.agent_invites (public._norm_phone(phone))
  where claimed_at is null and cancelled_at is null;

-- ---------- команда: создать приглашение ----------
create or replace function public.admin_create_invite(p_name text, p_agency text, p_phone text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare v_tok text := public._new_invite_token(); v_id uuid; v_phone text := public._norm_phone(p_phone);
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'NAME_REQUIRED'; end if;
  if length(v_phone) < 9 or length(v_phone) > 15 then raise exception 'BAD_PHONE'; end if;
  -- у агента уже есть аккаунт с этим номером — тогда готовим объявления прямо в его аккаунте (044)
  if exists (select 1 from profiles where phone_verified_at is not null and public._norm_phone(phone) = v_phone) then
    raise exception 'PHONE_HAS_ACCOUNT';
  end if;
  if exists (select 1 from agent_invites where public._norm_phone(phone) = v_phone
              and claimed_at is null and cancelled_at is null and created_at > now() - interval '30 days') then
    raise exception 'INVITE_EXISTS';
  end if;
  insert into agent_invites (full_name, agency_name, phone, token_hash, created_by)
  values (left(trim(p_name), 80), nullif(left(trim(coalesce(p_agency, '')), 80), ''), '+' || v_phone,
          public._invite_hash(v_tok), auth.uid())
  returning id into v_id;
  perform public._audit('invite_created', 'invite', v_id::text, trim(p_name) || ' +' || v_phone);
  return jsonb_build_object('id', v_id, 'token', v_tok, 'expires_at', now() + interval '7 days');
end $$;
grant execute on function public.admin_create_invite(text, text, text) to authenticated;

-- новая ссылка (старая перестаёт работать), ещё 7 дней
create or replace function public.admin_invite_new_link(p_invite uuid)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare v_tok text := public._new_invite_token();
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  update agent_invites set token_hash = public._invite_hash(v_tok), expires_at = now() + interval '7 days'
   where id = p_invite and claimed_at is null and cancelled_at is null;
  if not found then raise exception 'INVITE_NOT_FOUND'; end if;
  perform public._audit('invite_new_link', 'invite', p_invite::text, null);
  return jsonb_build_object('id', p_invite, 'token', v_tok, 'expires_at', now() + interval '7 days');
end $$;
grant execute on function public.admin_invite_new_link(uuid) to authenticated;

-- отменить: ссылка перестаёт работать, черновики удалятся вместе с приглашением через 30 дней
create or replace function public.admin_cancel_invite(p_invite uuid)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  update agent_invites set cancelled_at = now(), token_hash = null
   where id = p_invite and claimed_at is null and cancelled_at is null;
  if not found then raise exception 'INVITE_NOT_FOUND'; end if;
  perform public._audit('invite_cancelled', 'invite', p_invite::text, null);
end $$;
grant execute on function public.admin_cancel_invite(uuid) to authenticated;

-- черновик в ещё ничей профиль (форма)
create or replace function public.admin_create_invite_draft(p_invite uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid;
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  if not exists (select 1 from agent_invites where id = p_invite and claimed_at is null and cancelled_at is null) then
    raise exception 'INVITE_NOT_FOUND';
  end if;
  v_id := public._make_prepared(null, p, p_invite);
  perform public._audit('team_draft_created', 'property', v_id::text, 'for invite ' || p_invite);
  return v_id;
end $$;
grant execute on function public.admin_create_invite_draft(uuid, jsonb) to authenticated;

-- список приглашений для админки
create or replace function public.admin_invites()
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select case when not public.is_admin() then '[]'::jsonb else coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', i.id, 'full_name', i.full_name, 'agency_name', i.agency_name, 'phone', i.phone,
             'created_at', i.created_at, 'expires_at', i.expires_at, 'claimed_at', i.claimed_at,
             'created_by', (select full_name from profiles where id = i.created_by),
             'status', case when i.claimed_at is not null then 'claimed'
                            when i.cancelled_at is not null then 'cancelled'
                            when i.expires_at < now() then 'expired' else 'open' end,
             'drafts', (select count(*) from properties p where p.invite_id = i.id and p.status = 'prepared'))
           order by i.created_at desc)
      from agent_invites i
     where i.created_at > now() - interval '45 days'), '[]'::jsonb) end;
$$;
grant execute on function public.admin_invites() to authenticated;

-- ---------- агент: что по ссылке (показываем до входа, без лишних данных) ----------
create or replace function public.claim_invite_info(p_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions as $$
declare i agent_invites%rowtype;
begin
  select * into i from agent_invites where token_hash = public._invite_hash(p_token);
  if not found or i.cancelled_at is not null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if i.claimed_at is not null then return jsonb_build_object('ok', false, 'reason', 'claimed'); end if;
  if i.expires_at < now() then return jsonb_build_object('ok', false, 'reason', 'expired'); end if;
  return jsonb_build_object('ok', true, 'full_name', i.full_name, 'agency_name', i.agency_name,
    -- номер показываем частично: +260 97 ••• ••67
    'phone_hint', left(i.phone, 6) || ' ••• ••' || right(i.phone, 2),
    'drafts', (select count(*) from properties p where p.invite_id = i.id and p.status = 'prepared'),
    'expires_at', i.expires_at);
end $$;
grant execute on function public.claim_invite_info(text) to anon, authenticated;

-- ---------- агент: забрать профиль ----------
create or replace function public.claim_invite(p_token text)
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
grant execute on function public.claim_invite(text) to authenticated;

-- ---------- уборка: через 30 дней неиспользованные приглашения и их черновики удаляются ----------
create or replace function public.cleanup_agent_invites()
returns int language plpgsql security definer set search_path = public, extensions as $$
declare v_n int;
begin
  delete from properties p using agent_invites i
   where p.invite_id = i.id and p.owner_id is null and p.status = 'prepared'
     and i.claimed_at is null and i.created_at < now() - interval '30 days';
  delete from agent_invites where claimed_at is null and created_at < now() - interval '30 days';
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke execute on function public.cleanup_agent_invites() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'zumi-invite-cleanup';
    perform cron.schedule('zumi-invite-cleanup', '50 2 * * *', $c$select public.cleanup_agent_invites()$c$);
  end if;
end $$;

-- -- проверка
select public._norm_phone('0971234567') = '260971234567' as phone_ok,
       length(public._new_invite_token()) = 64 as token_ok,
       (select count(*) from pg_proc where proname in ('claim_invite', 'admin_create_invite', 'cleanup_agent_invites')) = 3 as functions_ok;
