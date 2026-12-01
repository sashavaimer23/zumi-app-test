-- =====================================================================
--  Zumi — 043: умная подстройка сайта под человека («For you»)
--
--  Что делает:
--   • запоминает интересы: какие объявления человек открывает, что сохраняет,
--     кому пишет, какие фильтры ставит, и его ответ «что вы ищете?»;
--   • считает «профиль интересов»: аренда или покупка, тип, районы, цена, спальни
--     (свежие действия весят больше, старые постепенно «остывают»);
--   • подбирает объявления «For you» с понятной причиной («In Kabulonga, where you look most»).
--
--  Безопасно:
--   • только ДОБАВЛЯЕТ новое (таблица, функции, настройка) — старое не меняется;
--   • выключатель: app_settings 'personalize' = 'off' — блок «For you» и запись интересов выключаются;
--   • человек может выключить подстройку у себя и стереть историю (кнопка в профиле);
--   • история хранится не больше 180 дней, напрямую таблицу читать нельзя никому, кроме функций.
--  Откат: supabase/043_personalization_rollback.sql
-- =====================================================================

-- ---------- 1. настройка-выключатель ----------
insert into public.app_settings(key, value) values ('personalize', 'on')
on conflict (key) do nothing;

create or replace function public.personalize_on()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select value from app_settings where key = 'personalize'), 'on') = 'on';
$$;
grant execute on function public.personalize_on() to anon, authenticated;

-- ---------- 2. человек может выключить подстройку у себя ----------
alter table public.profiles add column if not exists personalize boolean not null default true;

-- ---------- 3. история интересов ----------
create table if not exists public.interest_events (
  id            bigserial primary key,
  user_id       uuid references public.profiles(id) on delete cascade,
  device_id     uuid,
  kind          text not null check (kind in ('view','save','contact','search','goal')),
  property_id   uuid references public.properties(id) on delete set null,
  deal_type     text check (deal_type in ('sale','rent')),
  property_type text,
  area_id       int references public.areas(id) on delete set null,
  price         numeric(14,2),
  currency      text,
  bedrooms      int,
  created_at    timestamptz not null default now(),
  check (user_id is not null or device_id is not null)
);
create index if not exists interest_events_user_idx   on public.interest_events(user_id, created_at desc);
create index if not exists interest_events_device_idx on public.interest_events(device_id, created_at desc);
alter table public.interest_events enable row level security;
-- политик для обычных людей нет: читать и писать можно только через функции ниже
drop policy if exists interest_events_admin_read on public.interest_events;
create policy interest_events_admin_read on public.interest_events for select using (public.is_admin());

-- метка устройства → uuid (кривую метку просто игнорируем)
create or replace function public._dev(p text)
returns uuid language sql immutable as $$
  select case when p ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then p::uuid end;
$$;

-- ---------- 4. записать действие ----------
-- p_kind: view | save | contact | search | goal
-- p_filters (для search и goal): {"deal":"rent|sale","type":"house|apartment|land|…","area_id":5,
--                                 "min_price":…, "max_price":…, "beds":2}
create or replace function public.track_interest(p_device text, p_kind text,
                                                 p_property uuid default null, p_filters jsonb default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_uid  uuid := auth.uid();
  v_dev  uuid := public._dev(p_device);
  v_p    properties%rowtype;
  v_n    int;
  v_type text;
  v_deal text;
begin
  if not public.personalize_on() then return; end if;
  if p_kind not in ('view','save','contact','search','goal') then return; end if;
  if v_uid is null and v_dev is null then return; end if;
  if v_uid is not null and exists (select 1 from profiles where id = v_uid and not personalize) then return; end if;

  -- защита от мусора: не больше 400 действий в сутки с одного человека/устройства
  select count(*) into v_n from interest_events
   where created_at > now() - interval '1 day'
     and ((v_uid is not null and user_id = v_uid) or (v_dev is not null and device_id = v_dev));
  if v_n >= 400 then return; end if;

  if p_property is not null then
    select * into v_p from properties where id = p_property;
    if not found then return; end if;
    -- свои объявления не считаем интересом
    if v_uid is not null and v_p.owner_id = v_uid then return; end if;
    -- один и тот же просмотр чаще раза в 10 минут не пишем
    if p_kind = 'view' and exists (
         select 1 from interest_events
          where property_id = p_property and kind = 'view' and created_at > now() - interval '10 minutes'
            and ((v_uid is not null and user_id = v_uid) or (v_dev is not null and device_id = v_dev))) then
      return;
    end if;
    insert into interest_events(user_id, device_id, kind, property_id, deal_type, property_type,
                                area_id, price, currency, bedrooms)
    values (v_uid, v_dev, p_kind, v_p.id, v_p.deal_type, v_p.property_type,
            v_p.area_id, v_p.price, v_p.currency, v_p.bedrooms);
  elsif p_filters is not null and p_kind in ('search','goal') then
    v_deal := nullif(p_filters->>'deal', '');
    if v_deal not in ('sale','rent') then v_deal := null; end if;
    v_type := nullif(p_filters->>'type', '');
    if v_type not in ('house','apartment','townhouse','land','commercial','office','room') then v_type := null; end if;
    -- пустой поиск ничего не говорит об интересах
    if v_deal is null and v_type is null and p_filters->>'area_id' is null
       and p_filters->>'max_price' is null and p_filters->>'beds' is null then
      return;
    end if;
    -- одинаковые поиски подряд (листание страниц) не дублируем
    if p_kind = 'search' and exists (
         select 1 from interest_events
          where kind = 'search' and created_at > now() - interval '3 minutes'
            and ((v_uid is not null and user_id = v_uid) or (v_dev is not null and device_id = v_dev))
            and deal_type is not distinct from v_deal and property_type is not distinct from v_type
            and area_id is not distinct from nullif(p_filters->>'area_id','')::int) then
      return;
    end if;
    insert into interest_events(user_id, device_id, kind, deal_type, property_type, area_id,
                                price, currency, bedrooms)
    values (v_uid, v_dev, p_kind, v_deal, v_type,
            (select id from areas where id = nullif(p_filters->>'area_id','')::int),
            nullif(p_filters->>'max_price','')::numeric,
            case when p_filters->>'max_price' is not null then coalesce(nullif(p_filters->>'currency',''), 'ZMW') end,
            nullif(p_filters->>'beds','')::int);
  end if;
exception when others then
  return; -- запись интересов никогда не должна ломать сайт
end;
$$;
grant execute on function public.track_interest(text, text, uuid, jsonb) to anon, authenticated;

-- ---------- 5. профиль интересов ----------
-- вес: открыл 1, поиск 2, сохранил 4, написал/позвонил 6, ответ «что ищете» 8;
-- «остывание»: через 3 недели действие весит в ~2.7 раза меньше (ответ «что ищете» — через 2 месяца)
create or replace function public._interest_rows(p_uid uuid, p_dev uuid)
returns table(deal_type text, property_type text, area_id int, price numeric, currency text,
              bedrooms int, w float8)
language sql stable security definer set search_path = public as $$
  select e.deal_type, e.property_type, e.area_id, e.price, e.currency, e.bedrooms,
         (case e.kind when 'view' then 1 when 'search' then 2 when 'save' then 4
                      when 'contact' then 6 when 'goal' then 8 else 1 end)
         * exp(- extract(epoch from now() - e.created_at) / 86400.0
                / case when e.kind = 'goal' then 60 else 21 end) as w
    from interest_events e
   where e.created_at > now() - interval '180 days'
     and ((p_uid is not null and e.user_id = p_uid) or (p_dev is not null and e.device_id = p_dev));
$$;

create or replace function public._interest_profile(p_uid uuid, p_dev uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_total float8; v_deal text; v_deal_share float8; v_type text; v_beds int;
  v_lo numeric; v_hi numeric; v_areas jsonb; v_types jsonb;
begin
  select coalesce(sum(w), 0) into v_total from public._interest_rows(p_uid, p_dev);
  if v_total < 2.5 then
    return jsonb_build_object('ready', false, 'weight', round(v_total::numeric, 2));
  end if;

  select r.deal_type, sum(r.w) / v_total into v_deal, v_deal_share
    from public._interest_rows(p_uid, p_dev) r where r.deal_type is not null
   group by r.deal_type order by sum(r.w) desc limit 1;

  select coalesce(jsonb_agg(jsonb_build_object('type', t, 'w', round(s::numeric, 2)) order by s desc), '[]'::jsonb),
         (array_agg(t order by s desc))[1]
    into v_types, v_type
    from (select r.property_type t, sum(r.w) s from public._interest_rows(p_uid, p_dev) r
           where r.property_type is not null and (v_deal is null or r.deal_type = v_deal)
           group by 1 order by 2 desc limit 3) x;

  select coalesce(jsonb_agg(jsonb_build_object('id', x.area_id, 'name', a.name, 'w', round(x.s::numeric, 2))
                            order by x.s desc), '[]'::jsonb)
    into v_areas
    from (select r.area_id, sum(r.w) s from public._interest_rows(p_uid, p_dev) r
           where r.area_id is not null and (v_deal is null or r.deal_type = v_deal)
           group by 1 order by 2 desc limit 5) x
    join areas a on a.id = x.area_id;

  -- бюджет: обычный разброс цен того, что человек смотрит (в кватчах, для основного типа сделки)
  select percentile_cont(0.15) within group (order by r.price),
         percentile_cont(0.85) within group (order by r.price)
    into v_lo, v_hi
    from public._interest_rows(p_uid, p_dev) r
   where r.price is not null and r.price > 0 and coalesce(r.currency, 'ZMW') = 'ZMW'
     and (v_deal is null or r.deal_type = v_deal);

  select round(sum(r.bedrooms * r.w) / nullif(sum(r.w), 0))::int into v_beds
    from public._interest_rows(p_uid, p_dev) r
   where r.bedrooms is not null and r.bedrooms > 0 and (v_deal is null or r.deal_type = v_deal);

  return jsonb_build_object(
    'ready', true, 'weight', round(v_total::numeric, 2),
    'deal', v_deal, 'deal_share', round(coalesce(v_deal_share, 0)::numeric, 2),
    'type', v_type, 'types', v_types, 'areas', v_areas,
    'price_lo', v_lo, 'price_hi', v_hi, 'beds', v_beds);
end;
$$;

-- коротко о себе: «Based on: Rent · Apartments · Kabulonga · up to K15,000»
create or replace function public.my_interests(p_device text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.personalize_on() then return jsonb_build_object('ready', false, 'off', true); end if;
  if auth.uid() is not null and exists (select 1 from profiles where id = auth.uid() and not personalize) then
    return jsonb_build_object('ready', false, 'disabled', true);
  end if;
  return public._interest_profile(auth.uid(), public._dev(p_device));
end;
$$;
grant execute on function public.my_interests(text) to anon, authenticated;

-- ---------- 6. подбор «For you» ----------
create or replace function public.recommend_for_me(p_device text, p_limit int default 12)
returns table(id uuid, reason text, score float8)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_uid  uuid := auth.uid();
  v_dev  uuid := public._dev(p_device);
  v_prof jsonb;
  v_deal text; v_strict boolean; v_lo numeric; v_hi numeric; v_beds int;
  v_maxa float8; v_maxt float8;
begin
  if not public.personalize_on() then return; end if;
  if v_uid is not null and exists (select 1 from profiles where profiles.id = v_uid and not personalize) then return; end if;
  v_prof := public._interest_profile(v_uid, v_dev);
  if not coalesce((v_prof->>'ready')::boolean, false) then return; end if;

  v_deal   := v_prof->>'deal';
  v_strict := coalesce((v_prof->>'deal_share')::float8, 0) >= 0.6;   -- явно ищет только аренду или только покупку
  v_lo     := (v_prof->>'price_lo')::numeric;
  v_hi     := (v_prof->>'price_hi')::numeric;
  v_beds   := (v_prof->>'beds')::int;
  select max((a->>'w')::float8) into v_maxa from jsonb_array_elements(v_prof->'areas') a;
  select max((t->>'w')::float8) into v_maxt from jsonb_array_elements(v_prof->'types') t;

  return query
  with cand as (
    select f.id, f.deal_type, f.property_type, f.area_id, f.area_name, f.price, f.currency, f.bedrooms,
           f.created_at, f.is_promoted
      from property_feed f
     where f.status = 'active' and f.is_fresh and coalesce(f.dup_lead, true)
       and (v_uid is null or f.owner_id is distinct from v_uid)
       and (not v_strict or f.deal_type = v_deal)
     order by f.created_at desc
     limit 600
  ), scored as (
    select c.*,
           coalesce((select (a->>'w')::float8 from jsonb_array_elements(v_prof->'areas') a
                      where (a->>'id')::int = c.area_id), 0) / nullif(v_maxa, 0) as s_area,
           coalesce((select (t->>'w')::float8 from jsonb_array_elements(v_prof->'types') t
                      where t->>'type' = c.property_type), 0) / nullif(v_maxt, 0) as s_type,
           case when v_hi is null or c.currency <> 'ZMW' then 0.3
                when c.price between coalesce(v_lo, 0) * 0.85 and v_hi * 1.15 then 1
                when c.price <= v_hi * 1.4 then 0.4 else 0 end as s_price,
           case when v_beds is null or c.bedrooms is null then 0.3
                when abs(c.bedrooms - v_beds) = 0 then 1
                when abs(c.bedrooms - v_beds) = 1 then 0.5 else 0 end as s_beds,
           case when v_deal is null then 0.5 when c.deal_type = v_deal then 1 else 0 end as s_deal,
           case when c.created_at > now() - interval '7 days' then 1 else 0 end as s_new
      from cand c
  ), viewed as (
    -- уже открытые за последние 2 дня — ниже (человек их видел)
    select distinct e.property_id from interest_events e
     where e.property_id is not null and e.created_at > now() - interval '2 days'
       and ((v_uid is not null and e.user_id = v_uid) or (v_dev is not null and e.device_id = v_dev))
  )
  select s.id,
         case
           when coalesce(s.s_area, 0) >= 0.5 and s.area_name is not null then 'In ' || s.area_name || ', where you look most'
           when s.s_price = 1 and v_hi is not null then 'In your budget'
           when coalesce(s.s_type, 0) >= 0.5 then 'Like the homes you look at'
           when s.s_new = 1 then 'New on Zumi'
           else 'You may like it'
         end,
         (3 * coalesce(s.s_area, 0) + 2 * coalesce(s.s_type, 0) + 2 * s.s_price + s.s_beds
          + 2 * s.s_deal + 0.8 * s.s_new + case when s.is_promoted then 0.3 else 0 end
          - case when s.id in (select property_id from viewed) then 2.5 else 0 end)::float8 as sc
    from scored s
   order by sc desc, s.created_at desc
   limit greatest(1, least(coalesce(p_limit, 12), 40));
end;
$$;
grant execute on function public.recommend_for_me(text, int) to anon, authenticated;

-- ---------- 7. после входа: история с этого устройства переходит в аккаунт ----------
create or replace function public.merge_device_interests(p_device text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public._dev(p_device) is null then return; end if;
  update interest_events set user_id = auth.uid()
   where device_id = public._dev(p_device) and user_id is null;
end;
$$;
grant execute on function public.merge_device_interests(text) to authenticated;

-- ---------- 8. «стереть мои рекомендации» и «не подстраивать под меня» ----------
create or replace function public.reset_my_interests(p_device text)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from interest_events
   where (auth.uid() is not null and user_id = auth.uid())
      or (public._dev(p_device) is not null and device_id = public._dev(p_device) and user_id is null);
end;
$$;
grant execute on function public.reset_my_interests(text) to anon, authenticated;

create or replace function public.set_personalize(p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
  update profiles set personalize = coalesce(p_on, true) where id = auth.uid();
  if not coalesce(p_on, true) then
    delete from interest_events where user_id = auth.uid();
  end if;
end;
$$;
grant execute on function public.set_personalize(boolean) to authenticated;

-- ---------- 9. флаг для приложения ----------
create or replace function public.app_flags()
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('promotion', public.promotion_on(), 'ads', public.ads_on(),
                            'wa_verify', public._wa_verify_number(), 'billing', public.billing_on(),
                            'rooms', public.rooms_on(),
                            'chat_stop_words', (select value from app_settings where key = 'chat_stop_words'),
                            'personalize', public.personalize_on());
$$;
grant execute on function public.app_flags() to anon, authenticated;

-- ---------- 10. уборка: история старше 180 дней удаляется каждую ночь ----------
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'zumi-interest-cleanup';
    perform cron.schedule('zumi-interest-cleanup', '40 2 * * *',
      $c$delete from public.interest_events where created_at < now() - interval '180 days'$c$);
  end if;
end $$;

-- -- проверка
select public.personalize_on() as personalize_ok,
       (select count(*) from information_schema.tables where table_name = 'interest_events') = 1 as table_ok,
       (public.app_flags() ? 'personalize') as flags_ok;
