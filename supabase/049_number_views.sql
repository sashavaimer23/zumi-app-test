-- =====================================================================
--  Zumi — 049: номера в объявлениях проще для тех, кто ищет жильё
--
--  Было: чтобы увидеть любой номер, нужно подтвердить телефон.
--  Стало:
--   • подтверждена почта (письмо при регистрации или вход через Google) — до 3 номеров в день;
--   • подтверждён телефон (WhatsApp / SMS) — до 15 номеров в день, как раньше;
--   • на 4-м номере без телефона — «подтвердите телефон, чтобы видеть до 15 в день».
--  Размещать объявления — по-прежнему только с подтверждённым телефоном (ничего не меняется).
--  Ничего не удаляет, правила доступа (RLS) не меняются.
-- =====================================================================

-- сколько номеров в день можно этому человеку: 15 — телефон, 3 — только почта, 0 — почта не подтверждена
create or replace function public._reveal_allowance(uid uuid)
returns int language sql stable security definer set search_path = public, extensions as $$
  select case
    when exists (select 1 from profiles where id = uid and phone_verified_at is not null) then 15
    when exists (select 1 from auth.users where id = uid and email_confirmed_at is not null) then 3
    else 0 end;
$$;
revoke execute on function public._reveal_allowance(uuid) from public, anon, authenticated;

create or replace function public.reveal_phone(pid uuid)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  uid uuid := auth.uid();
  p record;
  me record;
  v_allow int;
begin
  if uid is null then raise exception 'AUTH'; end if;
  select pr.banned_at, pr.phone_verified_at into me from profiles pr where pr.id = uid;
  if me.banned_at is not null then raise exception 'ACCOUNT_BLOCKED'; end if;

  select pp.owner_id, pp.contact_phone, pp.status, pp.is_demo, coalesce(o.contact_mode, 'phone') as mode
    into p from properties pp left join profiles o on o.id = pp.owner_id where pp.id = pid;
  if p is null then raise exception 'NOT_FOUND'; end if;
  if p.owner_id = uid then return p.contact_phone; end if;           -- своё объявление
  if p.status <> 'active' then raise exception 'NOT_FOUND'; end if;
  if public._risk_blocks_phone(pid) then raise exception 'UNDER_REVIEW'; end if;
  v_allow := public._reveal_allowance(uid);
  if v_allow = 0 then raise exception 'PHONE_NOT_VERIFIED'; end if;   -- даже почта не подтверждена
  if p.mode = 'chat' then raise exception 'CHAT_ONLY'; end if;
  if coalesce(p.contact_phone, '') = '' then raise exception 'NO_PHONE'; end if;

  if not exists (select 1 from phone_reveals where user_id = uid and property_id = pid
                   and created_at > now() - interval '1 day') then
    if (select count(*) from phone_reveals where user_id = uid and created_at > now() - interval '1 day') >= v_allow then
      if me.phone_verified_at is null then raise exception 'PHONE_FOR_MORE'; end if;
      raise exception 'REVEAL_LIMIT';
    end if;
    insert into phone_reveals (user_id, property_id) values (uid, pid);
    perform public._campaign_bump(pid, 'call');
  end if;
  return p.contact_phone;
end $$;
grant execute on function public.reveal_phone(uuid) to authenticated;

create or replace function public.reveal_agent_whatsapp(agent uuid)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  uid uuid := auth.uid();
  a record;
  me record;
  v_allow int;
begin
  if uid is null then raise exception 'AUTH'; end if;
  select pr.banned_at, pr.phone_verified_at into me from profiles pr where pr.id = uid;
  if me.banned_at is not null then raise exception 'ACCOUNT_BLOCKED'; end if;

  select pr.role, pr.whatsapp, pr.banned_at, coalesce(pr.contact_mode, 'phone') as mode
    into a from profiles pr where pr.id = agent;
  if a is null or a.role <> 'agent' or a.banned_at is not null then raise exception 'NOT_FOUND'; end if;
  if agent = uid then return a.whatsapp; end if;
  v_allow := public._reveal_allowance(uid);
  if v_allow = 0 then raise exception 'PHONE_NOT_VERIFIED'; end if;
  if a.mode = 'chat' then raise exception 'CHAT_ONLY'; end if;
  if coalesce(a.whatsapp, '') = '' then raise exception 'NO_PHONE'; end if;

  if not exists (select 1 from phone_reveals where user_id = uid and agent_id = agent
                   and created_at > now() - interval '1 day') then
    if (select count(*) from phone_reveals where user_id = uid and created_at > now() - interval '1 day') >= v_allow then
      if me.phone_verified_at is null then raise exception 'PHONE_FOR_MORE'; end if;
      raise exception 'REVEAL_LIMIT';
    end if;
    insert into phone_reveals (user_id, agent_id) values (uid, agent);
  end if;
  return a.whatsapp;
end $$;
grant execute on function public.reveal_agent_whatsapp(uuid) to authenticated;

-- -- проверка
select position('PHONE_FOR_MORE' in pg_get_functiondef('public.reveal_phone(uuid)'::regprocedure)) > 0 as listing_ok,
       position('PHONE_FOR_MORE' in pg_get_functiondef('public.reveal_agent_whatsapp(uuid)'::regprocedure)) > 0 as agent_ok;
