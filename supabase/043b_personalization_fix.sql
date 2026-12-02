-- =====================================================================
--  Zumi — 043b: исправление «For you» для гостей
--  (объявления без владельца — например, демо — тоже попадают в подборку)
--  Можно запускать повторно.
-- =====================================================================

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

-- -- проверка: подборка для пробного гостя, который ищет аренду
-- (Supabase показывает результат только последней строки, поэтому число — в самом конце)
select public.reset_my_interests('d0000000-0000-4000-8000-0000000c1a0e');
select public.track_interest('d0000000-0000-4000-8000-0000000c1a0e', 'goal', null, '{"deal":"rent"}');
select count(*) as for_you_count from public.recommend_for_me('d0000000-0000-4000-8000-0000000c1a0e', 12);
