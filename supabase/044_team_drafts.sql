-- =====================================================================
--  Zumi — 044: команда готовит объявления за агента, агент сам публикует
--
--  Как работает:
--   • команда (Admin → New accounts → карточка агента) создаёт объявление или импортирует
--     таблицу CSV — объявления попадают в аккаунт агента со статусом «prepared»
--     («подготовлено командой»): публично не видны, в лимит не идут, модерация их не трогает;
--   • агент получает письмо «Your listings are ready — review and publish», в «My listings»
--     видит пометку «Prepared by Zumi team» и кнопку «Publish»;
--   • опубликовать может только сам агент — дальше всё как обычно: лимит, подтверждённый телефон,
--     лицензия ZIEA (если правило включено), модерация, проверка на мошенников (042);
--   • кто из команды что сделал — в журнале admin_audit.
--
--  Ничего не удаляет и не меняет правила доступа (RLS). Меняет:
--   • список статусов объявления: добавлен 'prepared';
--   • moderate_new_listing и enforce_listing_limit: одна строка «prepared не трогать» в начале,
--     остальное — как было;
--   • email_due: добавлено письмо агенту о подготовленных объявлениях (остальные письма как были).
--  Правило «аккаунт команды не публикует от своего имени» (no_team_listings) не меняется:
--  объявление всегда принадлежит агенту, команда только его готовит.
--  Откат: supabase/044_team_drafts_rollback.sql
-- =====================================================================

-- ---------- 1. новый статус и кто подготовил ----------
alter table public.properties drop constraint if exists properties_status_check;
alter table public.properties add constraint properties_status_check
  check (status in ('draft', 'prepared', 'pending', 'active', 'sold', 'rented', 'archived'));

alter table public.properties add column if not exists prepared_by uuid references public.profiles(id) on delete set null;
alter table public.properties add column if not exists prepared_at timestamptz;
create index if not exists properties_prepared_idx on public.properties (owner_id) where status = 'prepared';

-- ---------- 2. модерация и лимит не трогают подготовленное командой ----------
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
  -- сразу в поиск — только проверенным (риск объявления пересчитается после вставки и фото)
  if public._trusted(new.owner_id) then
    new.approved_at := now();
  else
    new.status := 'pending';
    new.approved_at := null;
  end if;
  new.moderation_note := null;
  return new;
end $$;

create or replace function public.enforce_listing_limit()
returns trigger language plpgsql security definer set search_path = public, extensions as $$
declare q record;
begin
  -- 044: подготовленное командой место не занимает — лимит проверится при публикации
  if new.status = 'prepared' then return new; end if;
  if new.is_demo or new.owner_id is null then return new; end if;
  if tg_op = 'UPDATE' and not (new.status in ('active', 'draft', 'pending')
                               and old.status not in ('active', 'draft', 'pending')) then
    return new;
  end if;
  select * into q from public.listing_quota(new.owner_id);
  if q.used >= q.allowed then
    raise exception 'LISTING_LIMIT_REACHED' using hint = 'Buy an extra listing slot';
  end if;
  return new;
end $$;

-- ---------- 3. общий «сборщик» черновика из данных (форма и таблица) ----------
-- p: {"title","description","deal_type":"rent|sale","property_type","price","currency":"ZMW|USD",
--     "rent_period":"month|day","bedrooms","bathrooms","area_sqm","area_id" или "area" (название района),
--     "address","lat","lng","contact_phone","amenities":[…],"units_total","units_available","advance_months"}
create or replace function public._make_prepared(p_owner uuid, p jsonb, p_invite uuid default null)
returns uuid language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id    uuid;
  v_area  areas%rowtype;
  v_deal  text := lower(trim(coalesce(p->>'deal_type', '')));
  v_type  text := lower(trim(coalesce(p->>'property_type', '')));
  v_price numeric := nullif(regexp_replace(coalesce(p->>'price', ''), '[^0-9.]', '', 'g'), '')::numeric;
  v_title text := left(trim(coalesce(p->>'title', '')), 120);
  v_lat   float8 := nullif(p->>'lat', '')::float8;
  v_lng   float8 := nullif(p->>'lng', '')::float8;
  v_phone text;
  v_name  text;
begin
  if v_deal in ('buy', 'for sale') then v_deal := 'sale'; end if;
  if v_deal in ('rental', 'to rent', 'for rent') then v_deal := 'rent'; end if;
  if v_deal not in ('rent', 'sale') then raise exception 'BAD_DEAL_TYPE'; end if;
  if v_type in ('flat', 'apartments') then v_type := 'apartment'; end if;
  if v_type in ('plot', 'plots') then v_type := 'land'; end if;
  if v_type in ('houses') then v_type := 'house'; end if;
  if v_type not in ('house', 'apartment', 'townhouse', 'land', 'commercial', 'office', 'room') then
    raise exception 'BAD_PROPERTY_TYPE';
  end if;
  if length(v_title) < 3 then raise exception 'TITLE_REQUIRED'; end if;
  if v_price is null or v_price <= 0 then raise exception 'PRICE_REQUIRED'; end if;

  if nullif(p->>'area_id', '') is not null then
    select * into v_area from areas where id = (p->>'area_id')::int;
  elsif nullif(trim(p->>'area'), '') is not null then
    select * into v_area from areas where lower(name) = lower(trim(p->>'area')) order by id limit 1;
    if not found then raise exception 'UNKNOWN_AREA'; end if;
  end if;

  if p_owner is not null then
    select coalesce(nullif(trim(agency_name), ''), full_name), phone into v_name, v_phone from profiles where id = p_owner;
  else
    select coalesce(nullif(trim(agency_name), ''), full_name), phone into v_name, v_phone from agent_invites where id = p_invite;
  end if;

  insert into properties (owner_id, title, description, deal_type, property_type, price, currency, rent_period,
                          bedrooms, bathrooms, area_sqm, amenities, area_id, location, address,
                          contact_phone, contact_name, units_total, units_available, advance_months,
                          nearby, room_info, status, prepared_by, prepared_at, invite_id)
  values (p_owner, v_title, left(trim(coalesce(p->>'description', '')), 4000), v_deal, v_type, v_price,
          case when upper(coalesce(p->>'currency', '')) = 'USD' then 'USD' else 'ZMW' end,
          case when v_deal = 'rent' then
                 case when lower(coalesce(p->>'rent_period', '')) = 'day' then 'day' else 'month' end end,
          case when v_type = 'land' then null else nullif(p->>'bedrooms', '')::int end,
          case when v_type = 'land' then null else nullif(p->>'bathrooms', '')::int end,
          nullif(regexp_replace(coalesce(p->>'area_sqm', ''), '[^0-9.]', '', 'g'), '')::numeric,
          coalesce((select array_agg(x) from jsonb_array_elements_text(
                      case when jsonb_typeof(p->'amenities') = 'array' then p->'amenities' else '[]'::jsonb end) x),
                   '{}'),
          v_area.id,
          case when v_lat is not null and v_lng is not null
               then st_setsrid(st_makepoint(v_lng, v_lat), 4326)::geography
               when v_area.id is not null then v_area.center
               else st_setsrid(st_makepoint(28.2833, -15.4167), 4326)::geography end,
          nullif(trim(coalesce(p->>'address', '')), ''),
          coalesce(nullif(trim(p->>'contact_phone'), ''), v_phone, ''),
          v_name,
          nullif(p->>'units_total', '')::int, nullif(p->>'units_available', '')::int,
          nullif(p->>'advance_months', '')::int,
          case when jsonb_typeof(p->'nearby') = 'object' then p->'nearby' else '{}'::jsonb end,
          case when v_type = 'room' and jsonb_typeof(p->'room_info') = 'object' then p->'room_info' end,
          'prepared', auth.uid(), now(), p_invite)
  returning id into v_id;
  return v_id;
end $$;
revoke execute on function public._make_prepared(uuid, jsonb, uuid) from public, anon, authenticated;

-- ссылка на приглашение (используется в 045 — «забрать профиль»); здесь только колонка
create table if not exists public.agent_invites (
  id           uuid primary key default gen_random_uuid(),
  full_name    text not null,
  agency_name  text,
  phone        text not null,
  token_hash   text unique,
  created_by   uuid references public.profiles(id) on delete set null,
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '7 days',
  claimed_by   uuid references public.profiles(id) on delete set null,
  claimed_at   timestamptz,
  cancelled_at timestamptz
);
alter table public.agent_invites enable row level security;   -- без политик: только через функции
alter table public.properties add column if not exists invite_id uuid references public.agent_invites(id) on delete cascade;

-- кому команда может готовить объявления: агент, не заблокирован, не аккаунт команды
create or replace function public._draft_target(p_agent uuid)
returns profiles language plpgsql stable security definer set search_path = public, extensions as $$
declare v profiles%rowtype;
begin
  select * into v from profiles where id = p_agent;
  if not found then raise exception 'USER_NOT_FOUND'; end if;
  if v.role = 'admin' then raise exception 'TEAM_ACCOUNT'; end if;
  if v.role <> 'agent' then raise exception 'NOT_AN_AGENT'; end if;
  if v.banned_at is not null then raise exception 'ACCOUNT_BLOCKED'; end if;
  return v;
end $$;

-- ---------- 4. команда: одно объявление (форма) ----------
create or replace function public.admin_create_draft(p_agent uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = public, extensions as $$
declare v profiles%rowtype; v_id uuid;
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  v := public._draft_target(p_agent);
  v_id := public._make_prepared(p_agent, p);
  perform public._audit('team_draft_created', 'property', v_id::text,
                        'for agent ' || coalesce(v.full_name, '') || ' (' || p_agent || ')');
  return v_id;
end $$;
grant execute on function public.admin_create_draft(uuid, jsonb) to authenticated;

-- фото к подготовленному объявлению: файлы команда загружает в свою папку, сюда — ссылки
-- p_rows: [{"url":"…","thumb_url":"…"}, …] — по порядку (первое = обложка)
create or replace function public.admin_set_draft_images(p_property uuid, p_rows jsonb)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare v_n int;
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  if not exists (select 1 from properties where id = p_property and status = 'prepared') then
    raise exception 'NOT_PREPARED';   -- опубликованные объявления команда не меняет
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 30 then raise exception 'BAD_PHOTOS'; end if;
  delete from property_images where property_id = p_property;
  insert into property_images (property_id, url, thumb_url, sort_order)
  select p_property, r->>'url', nullif(r->>'thumb_url', ''), (o - 1)::int
    from jsonb_array_elements(p_rows) with ordinality as t(r, o)
   where coalesce(r->>'url', '') like 'https://%';
  get diagnostics v_n = row_count;
  perform public._audit('team_draft_photos', 'property', p_property::text, v_n || ' photos');
end $$;
grant execute on function public.admin_set_draft_images(uuid, jsonb) to authenticated;

-- ---------- 5. команда: импорт таблицы (CSV) ----------
-- p_rows: массив объектов (как p выше), до 200 строк. Каждая строка — отдельно: ошибка в одной не мешает другим.
-- Ответ: [{"row":1,"ok":true,"id":"…"}, {"row":2,"ok":false,"error":"PRICE_REQUIRED"}, …]
create or replace function public.admin_import_drafts(p_agent uuid, p_rows jsonb, p_invite uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v profiles%rowtype;
  r jsonb; i int := 0; v_id uuid; v_ok int := 0;
  res jsonb := '[]'::jsonb;
  v_err text;
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  if p_agent is not null then
    v := public._draft_target(p_agent);
  elsif p_invite is null or not exists (select 1 from agent_invites where id = p_invite
                                         and claimed_at is null and cancelled_at is null) then
    raise exception 'INVITE_NOT_FOUND';
  end if;
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'BAD_TABLE'; end if;
  if jsonb_array_length(p_rows) > 200 then raise exception 'TOO_MANY_ROWS'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      v_id := public._make_prepared(p_agent, r, p_invite);
      v_ok := v_ok + 1;
      res := res || jsonb_build_array(jsonb_build_object('row', i, 'ok', true, 'id', v_id));
    exception when others then
      get stacked diagnostics v_err = message_text;
      res := res || jsonb_build_array(jsonb_build_object('row', i, 'ok', false, 'error', left(v_err, 120)));
    end;
  end loop;
  perform public._audit('team_drafts_imported', case when p_agent is not null then 'user' else 'invite' end,
                        coalesce(p_agent, p_invite)::text,
                        v_ok || ' of ' || i || ' rows' || coalesce(' for agent ' || v.full_name, ''));
  return res;
end $$;
grant execute on function public.admin_import_drafts(uuid, jsonb, uuid) to authenticated;

-- команда может убрать СВОЙ неопубликованный черновик (например, ошиблась агентом)
create or replace function public.admin_delete_draft(p_property uuid)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  delete from properties where id = p_property and status = 'prepared';
  if not found then raise exception 'NOT_PREPARED'; end if;
  perform public._audit('team_draft_deleted', 'property', p_property::text, null);
end $$;
grant execute on function public.admin_delete_draft(uuid) to authenticated;

-- сколько подготовленных ждут у агента (для карточки в админке)
create or replace function public.admin_prepared_count(p_agent uuid)
returns int language sql stable security definer set search_path = public, extensions as $$
  select case when public.is_admin()
              then (select count(*)::int from properties where owner_id = p_agent and status = 'prepared') end;
$$;
grant execute on function public.admin_prepared_count(uuid) to authenticated;

-- ---------- 6. агент публикует сам ----------
create or replace function public.publish_prepared(p_property uuid)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare v_status text;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
  if not exists (select 1 from properties where id = p_property and owner_id = auth.uid() and status = 'prepared') then
    raise exception 'NOT_PREPARED';
  end if;
  if public._needs_onboarding(auth.uid()) then raise exception 'FINISH_SIGNUP'; end if;
  -- как при обычной публикации: проверенным — сразу в поиск, остальным — на проверку
  v_status := case when public._trusted(auth.uid()) then 'active' else 'pending' end;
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

-- ---------- 7. письмо агенту: «Your listings are ready — review and publish» ----------
do $mig$
declare
  v_src text;
begin
  select pg_get_functiondef('public.email_due(int)'::regprocedure) into v_src;
  if v_src is null or position('team_drafts' in v_src) > 0 then return; end if;
  -- добавляем ещё один источник писем, всё остальное в функции не меняется
  v_src := replace(v_src, '  allx as (',
'  team_drafts as (
    select x.owner_id as user_id, ''team_drafts''::text as kind, x.owner_id as ref_id, 2 as prio,
           jsonb_build_object(''count'', x.n, ''title'', x.title) as data
      from (select p.owner_id, count(*)::int as n, max(p.prepared_at) as last_at,
                   (array_agg(p.title order by p.prepared_at desc))[1] as title
              from properties p
             where p.status = ''prepared'' and p.owner_id is not null
               and p.prepared_at > now() - interval ''14 days''
             group by p.owner_id) x
     where x.last_at < now() - interval ''15 minutes''   -- команда успевает добавить всё пачкой
       and not exists (select 1 from email_log l
                        where l.user_id = x.owner_id and l.kind = ''team_drafts'' and l.sent_at > x.last_at)
  ),
  allx as (');
  v_src := replace(v_src, 'union all select * from plan_end', 'union all select * from plan_end union all select * from team_drafts');
  if position('select * from team_drafts' in v_src) = 0 then
    raise notice 'email_due: could not add team_drafts (layout changed) — skipped';
    return;
  end if;
  execute v_src;
end $mig$;

-- -- проверка
select (select count(*) from information_schema.columns
         where table_name = 'properties' and column_name in ('prepared_by', 'prepared_at', 'invite_id')) = 3 as columns_ok,
       position('prepared' in pg_get_constraintdef((select oid from pg_constraint where conname = 'properties_status_check'))) > 0 as status_ok,
       position('team_drafts' in pg_get_functiondef('public.email_due(int)'::regprocedure)) > 0 as email_ok;
