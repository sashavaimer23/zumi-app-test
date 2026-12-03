-- =====================================================================
--  Zumi — 047: номера агентов не лежат на страницах + счётчик нажатий на важные кнопки
--
--  1) Номер агента больше не отдаётся вместе со страницей (его нельзя собрать роботом
--     со всех страниц сайта). Кнопки WhatsApp / Call на странице агента берут номер
--     в момент нажатия — через catalog_go(). Там же считаем нажатия и ставим предел
--     (с одного адреса — не больше 30 номеров в час, на весь сайт — не больше 600 в час).
--  2) На обычной странице объявления (из Google, поиска, чужого репоста) номера нет вовсе —
--     кнопка «Contact the agent on Zumi» ведёт в приложение (там номер — после регистрации).
--     Номер на странице агента и в объявлениях, открытых по его ссылке, остаётся (это его визитка).
--  3) click_stats — сколько раз и сколько разных людей нажали важные кнопки (по дням).
--     Отчёт: select * from public.click_report(30);   (только команда)
--
--  Ничего не удаляет. Правила доступа (RLS) не меняются; новые таблицы — только через функции.
--  Откат: supabase/047_contact_clicks_rollback.sql
-- =====================================================================

-- ---------- 1. счётчик нажатий ----------
create table if not exists public.click_stats (
  day    date not null default current_date,
  kind   text not null,
  target uuid not null default '00000000-0000-0000-0000-000000000000',
  n      int  not null default 0,        -- всего нажатий
  people int  not null default 0,        -- разных людей (один человек считается раз в день)
  primary key (day, kind, target)
);
alter table public.click_stats enable row level security;   -- только через функции

-- какие кнопки считаем (подпись — для отчёта)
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
  end;
$$;

create or replace function public._count_click(p_kind text, p_target uuid, p_viewer text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  v_t uuid := coalesce(p_target, '00000000-0000-0000-0000-000000000000');
  v_new boolean;
begin
  if public._click_label(p_kind) is null then return; end if;
  v_new := public._first_event(v_t, 'click:' || p_kind, p_viewer);
  insert into click_stats (day, kind, target, n, people) values (current_date, p_kind, v_t, 1, case when v_new then 1 else 0 end)
  on conflict (day, kind, target) do update
    set n = click_stats.n + 1, people = click_stats.people + case when v_new then 1 else 0 end;
end $$;
revoke execute on function public._count_click(text, uuid, text) from public, anon, authenticated;

-- приложение: нажали важную кнопку (без ожидания ответа; ошибки не мешают человеку)
create or replace function public.track_click(p_kind text, p_target uuid default null, p_device text default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_kind is null or left(p_kind, 4) <> 'app_' then return; end if;
  perform public._count_click(p_kind, p_target, p_device);
end $$;
grant execute on function public.track_click(text, uuid, text) to anon, authenticated;

-- ---------- 2. номер агента — только по нажатию, с пределом ----------
create table if not exists public.go_limits (
  hour   timestamptz not null,
  client text not null,
  n      int not null default 0,
  primary key (hour, client)
);
alter table public.go_limits enable row level security;

-- p_kind: 'wa' | 'call'. p_client — адрес посетителя (передаёт сайт). Ответ: номер (только цифры) или null.
create or replace function public.catalog_go(p_slug text, p_kind text, p_listing uuid default null, p_client text default null)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  v_hour timestamptz := date_trunc('hour', now());
  v_client text := left(coalesce(nullif(trim(p_client), ''), 'unknown'), 64);
  v_n int;
  pr record;
begin
  if p_kind not in ('wa', 'call') then return null; end if;
  select id, role, slug, catalog_public_contact, phone_verified_at, whatsapp, phone into pr
    from profiles where slug = lower(trim(coalesce(p_slug, ''))) and banned_at is null;
  if pr.id is null or pr.role <> 'agent' or not pr.catalog_public_contact or pr.phone_verified_at is null then
    return null;
  end if;
  -- предел: с одного адреса и на весь сайт
  insert into go_limits (hour, client, n) values (v_hour, v_client, 1)
  on conflict (hour, client) do update set n = go_limits.n + 1 returning n into v_n;
  if v_n > 30 then raise exception 'TOO_MANY'; end if;
  insert into go_limits (hour, client, n) values (v_hour, '*', 1)
  on conflict (hour, client) do update set n = go_limits.n + 1 returning n into v_n;
  if v_n > 600 then raise exception 'TOO_MANY'; end if;
  perform public._count_click(case when p_kind = 'wa' then 'web_agent_wa' else 'web_agent_call' end, pr.id, 'ip:' || v_client);
  return nullif(regexp_replace(coalesce(nullif(pr.whatsapp, ''), pr.phone, ''), '[^0-9]', '', 'g'), '');
end $$;
grant execute on function public.catalog_go(text, text, uuid, text) to anon, authenticated;

-- сайт: «Contact on Zumi» на странице объявления
create or replace function public.web_click(p_kind text, p_target uuid default null, p_client text default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_kind <> 'web_listing_app' then return; end if;
  perform public._count_click(p_kind, p_target, 'ip:' || left(coalesce(nullif(trim(p_client), ''), 'unknown'), 64));
end $$;
grant execute on function public.web_click(text, uuid, text) to anon, authenticated;

-- ---------- 3. страницы больше не отдают номер: только «есть ли кнопки» ----------
create or replace function public.catalog_page(p_slug text)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', pr.id,
    'slug', pr.slug,
    'role', pr.role,
    'name', coalesce(nullif(trim(pr.full_name), ''), 'Agent'),
    'agency_name', nullif(trim(pr.agency_name), ''),
    'agency_id', pr.agency_id,
    'avatar_url', pr.avatar_url,
    'bio', pr.bio,
    'areas', pr.catalog_areas,
    'licensed', pr.role = 'agent' and pr.licence_verified_at is not null,
    'phone_checked', pr.phone_verified_at is not null,
    'since', to_char(pr.created_at, 'YYYY'),
    'contact', null,
    'has_contact', pr.role = 'agent' and pr.catalog_public_contact and pr.phone_verified_at is not null
                   and coalesce(nullif(pr.whatsapp, ''), pr.phone, '') ~ '[0-9]')
    from profiles pr
   where pr.slug = lower(trim(p_slug)) and pr.banned_at is null;
$$;
grant execute on function public.catalog_page(text) to anon, authenticated;

create or replace function public.owner_card(p_owner uuid)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', pr.id,
    'slug', pr.slug,
    'role', pr.role,
    'name', coalesce(nullif(trim(pr.full_name), ''), case when pr.role = 'agent' then 'Agent' else 'Owner' end),
    'agency_name', nullif(trim(pr.agency_name), ''),
    'agency_id', pr.agency_id,
    'avatar_url', pr.avatar_url,
    'bio', null,
    'areas', null,
    'licensed', pr.role = 'agent' and pr.licence_verified_at is not null,
    'phone_checked', pr.phone_verified_at is not null,
    'since', to_char(pr.created_at, 'YYYY'),
    'contact', null,
    'has_contact', pr.role = 'agent' and pr.slug is not null and pr.catalog_public_contact
                   and pr.phone_verified_at is not null and coalesce(nullif(pr.whatsapp, ''), pr.phone, '') ~ '[0-9]')
    from profiles pr
   where pr.id = p_owner and pr.banned_at is null;
$$;
grant execute on function public.owner_card(uuid) to anon, authenticated;

-- ---------- 4. отчёт для команды ----------
create or replace function public.click_report(p_days int default 30)
returns table (button text, clicks bigint, people bigint, today bigint, last_7_days bigint)
language sql stable security definer set search_path = public, extensions as $$
  select public._click_label(c.kind), sum(c.n), sum(c.people),
         coalesce(sum(c.n) filter (where c.day = current_date), 0),
         coalesce(sum(c.n) filter (where c.day > current_date - 7), 0)
    from click_stats c
   -- команда в приложении или ты в Supabase → SQL Editor (там вход под postgres)
   where (public.is_admin() or session_user = 'postgres')
     and c.day > current_date - greatest(1, least(coalesce(p_days, 30), 365))
   group by c.kind
   order by sum(c.n) desc;
$$;
revoke execute on function public.click_report(int) from public, anon;
grant execute on function public.click_report(int) to authenticated;

-- уборка: пределы старше суток не нужны
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'zumi-go-limits-cleanup';
    perform cron.schedule('zumi-go-limits-cleanup', '55 2 * * *',
      $c$delete from public.go_limits where hour < now() - interval '1 day'$c$);
  end if;
end $$;

-- -- проверка
select (public.catalog_page((select slug from profiles where slug is not null limit 1)) ->> 'contact') is null as numbers_hidden_ok,
       to_regclass('public.click_stats') is not null as clicks_ok,
       to_regprocedure('public.catalog_go(text,text,uuid,text)') is not null as go_ok;
