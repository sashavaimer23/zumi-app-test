-- =====================================================================
--  Zumi — откат 047: номер агента снова отдаётся вместе со страницей (как до 047).
--  Счётчик нажатий (click_stats) остаётся — он ничему не мешает.
-- =====================================================================
create or replace function public.catalog_page(p_slug text)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', pr.id, 'slug', pr.slug, 'role', pr.role,
    'name', coalesce(nullif(trim(pr.full_name), ''), 'Agent'),
    'agency_name', nullif(trim(pr.agency_name), ''), 'agency_id', pr.agency_id,
    'avatar_url', pr.avatar_url, 'bio', pr.bio, 'areas', pr.catalog_areas,
    'licensed', pr.role = 'agent' and pr.licence_verified_at is not null,
    'phone_checked', pr.phone_verified_at is not null,
    'since', to_char(pr.created_at, 'YYYY'),
    'contact', case when pr.role = 'agent' and pr.catalog_public_contact and pr.phone_verified_at is not null
                    then nullif(regexp_replace(coalesce(nullif(pr.whatsapp, ''), pr.phone, ''), '[^0-9]', '', 'g'), '')
               end)
    from profiles pr
   where pr.slug = lower(trim(p_slug)) and pr.banned_at is null;
$$;
create or replace function public.owner_card(p_owner uuid)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', pr.id, 'slug', pr.slug, 'role', pr.role,
    'name', coalesce(nullif(trim(pr.full_name), ''), case when pr.role = 'agent' then 'Agent' else 'Owner' end),
    'agency_name', nullif(trim(pr.agency_name), ''), 'agency_id', pr.agency_id,
    'avatar_url', pr.avatar_url, 'bio', null, 'areas', null,
    'licensed', pr.role = 'agent' and pr.licence_verified_at is not null,
    'phone_checked', pr.phone_verified_at is not null,
    'since', to_char(pr.created_at, 'YYYY'),
    'contact', case when pr.role = 'agent' and pr.slug is not null and pr.catalog_public_contact
                         and pr.phone_verified_at is not null
                    then nullif(regexp_replace(coalesce(nullif(pr.whatsapp, ''), pr.phone, ''), '[^0-9]', '', 'g'), '')
               end)
    from profiles pr
   where pr.id = p_owner and pr.banned_at is null;
$$;
select true as rollback_ok;
