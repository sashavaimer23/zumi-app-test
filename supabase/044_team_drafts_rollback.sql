-- Откат 044 (+045). Подготовленные командой черновики становятся обычными черновиками агента ('draft').
-- Неподтверждённые приглашения и черновики без владельца удаляются.
delete from public.properties where status = 'prepared' and owner_id is null;
update public.properties set status = 'draft' where status = 'prepared';
drop function if exists public.claim_profile(text), public.claim_profile_info(text), public.admin_invites(),
  public.admin_create_invite_draft(uuid, jsonb), public.admin_cancel_invite(uuid), public.admin_invite_new_link(uuid),
  public.admin_create_invite(text, text, text), public.cleanup_agent_invites(), public._new_invite_token(),
  public._invite_hash(text);
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'zumi-invite-cleanup';
  end if;
end $$;
drop function if exists public.publish_prepared(uuid), public.admin_prepared_count(uuid), public.admin_delete_draft(uuid),
  public.admin_import_drafts(uuid, jsonb, uuid), public.admin_set_draft_images(uuid, jsonb),
  public.admin_create_draft(uuid, jsonb), public._draft_target(uuid), public._make_prepared(uuid, jsonb, uuid);
alter table public.properties drop column if exists invite_id;
drop table if exists public.agent_invites;
alter table public.properties drop constraint if exists properties_status_check;
alter table public.properties add constraint properties_status_check
  check (status in ('draft', 'pending', 'active', 'sold', 'rented', 'archived'));
-- письмо team_drafts убираем из email_due
do $mig$
declare v_src text;
begin
  select pg_get_functiondef('public.email_due(int)'::regprocedure) into v_src;
  if position('team_drafts as (' in v_src) = 0 then return; end if;
  v_src := regexp_replace(v_src, '  team_drafts as \(.*?\n  \),\n  allx as \(', '  allx as (', 's');
  v_src := replace(v_src, ' union all select * from team_drafts', '');
  execute v_src;
end $mig$;
-- moderate_new_listing и enforce_listing_limit: строка про 'prepared' безвредна и может остаться
