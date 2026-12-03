-- =====================================================================
--  Zumi — 046: объявления сразу в поиске, команда смотрит их после
--
--  Было: объявления новых людей ждали проверки команды («Listings to check»).
--  Стало (выключатель app_settings.premoderation = 'false', по умолчанию):
--   • опубликовал — объявление сразу в поиске (и подготовленные командой — тоже, после Publish);
--   • в админке «New listings» — свежие объявления: Open / Hide (снять с причиной) / Block (аккаунт);
--   • защита от мошенников (042) больше не прячет объявления — подозрительные отмечаются
--     в Admin → Risk и письмом команде, решение (Hide / Block) — за командой;
--   • правила публикации как были: лимит, подтверждённый телефон, лицензия (если включено).
--  Вернуть проверку до публикации: update app_settings set value = 'true' where key = 'premoderation';
--  Ничего не удаляет и не меняет правила доступа (RLS).
--  Откат: supabase/046_publish_instantly_rollback.sql
-- =====================================================================

insert into public.app_settings (key, value) values ('premoderation', 'false') on conflict (key) do nothing;

create or replace function public._premoderation_on()
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select value from app_settings where key = 'premoderation'), 'false') = 'true';
$$;

-- просмотрено командой (после публикации)
alter table public.properties add column if not exists team_checked_at timestamptz;
alter table public.properties add column if not exists team_checked_by uuid references public.profiles(id) on delete set null;
create index if not exists properties_unchecked_idx on public.properties (created_at desc)
  where team_checked_at is null and status = 'active';

-- ---------- 1. новое объявление: сразу в поиск (если проверка до публикации выключена) ----------
create or replace function public.moderate_new_listing()
returns trigger language plpgsql security definer set search_path = public, extensions as $$
begin
  -- 044: подготовлено командой — ждёт, пока агент сам опубликует
  if new.status = 'prepared' then
    new.approved_at := null;
    return new;
  end if;
  if new.is_demo or new.owner_id is null then
    new.approved_at := coalesce(new.approved_at, now());
    return new;
  end if;
  -- 046: проверка до публикации выключена — сразу в поиск (риск пересчитается после вставки и фото)
  if public._trusted(new.owner_id) or not public._premoderation_on() then
    new.approved_at := now();
  else
    new.status := 'pending';
    new.approved_at := null;
  end if;
  new.moderation_note := null;
  return new;
end $$;

-- ---------- 2. подготовленное командой: после Publish — тоже сразу в поиск ----------
create or replace function public.publish_prepared(p_property uuid)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare v_status text;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
  if not exists (select 1 from properties where id = p_property and owner_id = auth.uid() and status = 'prepared') then
    raise exception 'NOT_PREPARED';
  end if;
  if public._needs_onboarding(auth.uid()) then raise exception 'FINISH_SIGNUP'; end if;
  v_status := case when public._trusted(auth.uid()) or not public._premoderation_on() then 'active' else 'pending' end;
  -- триггеры проверят лимит (LISTING_LIMIT_REACHED), телефон (PHONE_REQUIRED) и лицензию (LICENCE_REQUIRED)
  update properties
     set status = v_status,
         approved_at = case when v_status = 'active' then now() end,
         moderation_note = null,
         created_at = now(),          -- в поиске это новое объявление
         confirmed_at = now()
   where id = p_property;
  perform public._audit_sys('team_draft_published', 'property', p_property::text, v_status);
  return v_status;
end $$;
grant execute on function public.publish_prepared(uuid) to authenticated;

-- ---------- 3. команда: решение по объявлению на проверке — заодно «просмотрено» ----------
create or replace function public.admin_review_listing(pid uuid, approve boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  if approve then
    update properties set status = 'active', approved_at = now(), confirmed_at = now(), moderation_note = null,
                          team_checked_at = now(), team_checked_by = auth.uid()
     where id = pid;
  else
    update properties set status = 'archived', moderation_note = coalesce(nullif(trim(p_note), ''), 'Not approved'),
                          team_checked_at = now(), team_checked_by = auth.uid()
     where id = pid;
  end if;
  perform public._audit(case when approve then 'approve' else 'reject' end, 'listing', pid::text, p_note);
end $$;

-- ---------- 4. команда: свежие объявления в поиске, которые ещё никто не смотрел ----------
create or replace function public.admin_new_listings(p_days int default 14)
returns setof uuid language sql stable security definer set search_path = public, extensions as $$
  select p.id from properties p
   where public.is_admin()
     and p.status = 'active' and p.team_checked_at is null
     and not p.is_demo and p.owner_id is not null
     and p.created_at > now() - make_interval(days => greatest(1, least(coalesce(p_days, 14), 90)))
   order by p.created_at desc
   limit 200;
$$;
grant execute on function public.admin_new_listings(int) to authenticated;

create or replace function public.admin_check_listing(pid uuid)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  update properties set team_checked_at = now(), team_checked_by = auth.uid() where id = pid;
  perform public._audit('listing_checked', 'listing', pid::text, null);
end $$;
grant execute on function public.admin_check_listing(uuid) to authenticated;

-- ---------- 5. счётчик в админке: на проверке + новые непросмотренные ----------
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.admin_stats()'::regprocedure) into v_src;
  if v_src is null or position('team_checked_at' in v_src) > 0 then return; end if;
  v_src := replace(v_src,
    '''listings_new'', (select count(*) from properties where status = ''pending'')',
    '''listings_new'', (select count(*) from properties where status = ''pending''
                         or (status = ''active'' and team_checked_at is null and not is_demo and owner_id is not null
                             and created_at > now() - interval ''14 days''))');
  if position('team_checked_at' in v_src) = 0 then
    raise notice 'admin_stats: layout changed — counter not updated (everything else works)';
    return;
  end if;
  execute v_src;
end $mig$;

-- ---------- 5b. защита от мошенников больше не прячет объявления — только отмечает для команды ----------
-- (когда проверка до публикации выключена; включите premoderation — и прятать снова будет)
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.risk_recalc(uuid)'::regprocedure) into v_src;
  if v_src is null or position('risk_flag' in v_src) > 0 then return; end if;
  v_src := replace(v_src,
'    if l.status = ''active'' then
      update properties set status = ''pending'', approved_at = null,',
'    if l.status = ''active'' and not public._premoderation_on() then
      -- 046: не прячем, только сообщаем команде (не чаще раза в сутки на объявление)
      if not exists (select 1 from risk_alerts where property_id = l.id and created_at > now() - interval ''1 day'') then
        insert into risk_alerts (property_id, score, action) values (l.id, s, ''flag'');
        perform public._audit_sys(''risk_flag'', ''listing'', l.id::text, format(''risk %s'', s));
      end if;
    elsif l.status = ''active'' then
      update properties set status = ''pending'', approved_at = null,');
  if position('risk_flag' in v_src) = 0 then
    raise notice 'risk_recalc: layout changed — safety check still hides suspicious listings';
    return;
  end if;
  execute v_src;
end $mig$;

-- ---------- 6. всё, что уже ждёт проверки, — в поиск ----------
do $mig$
declare r record; v_ok int := 0; v_skip int := 0;
begin
  if public._premoderation_on() then return; end if;
  for r in select id from properties
            where status = 'pending' and not is_demo and owner_id is not null
  loop
    begin
      update properties set status = 'active', approved_at = now(), confirmed_at = now(), moderation_note = null
       where id = r.id;
      v_ok := v_ok + 1;
    exception when others then
      v_skip := v_skip + 1;   -- например, у автора не подтверждён телефон — остаётся на проверке
    end;
  end loop;
  raise notice 'published from the queue: %, left waiting: %', v_ok, v_skip;
end $mig$;

-- -- проверка
select not public._premoderation_on() as instant_ok,
       (select count(*) from information_schema.columns
         where table_name = 'properties' and column_name in ('team_checked_at', 'team_checked_by')) = 2 as columns_ok,
       position('team_checked_at' in pg_get_functiondef('public.admin_stats()'::regprocedure)) > 0 as counter_ok,
       position('risk_flag' in pg_get_functiondef('public.risk_recalc(uuid)'::regprocedure)) > 0 as risk_ok,
       (select count(*) from properties where status = 'pending') as still_waiting;
