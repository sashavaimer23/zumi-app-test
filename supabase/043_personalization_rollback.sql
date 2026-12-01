-- Откат 043: вернуть сайт как было до умной подстройки (ничего старого не трогает).
-- Обычно хватает выключателя: update app_settings set value = 'off' where key = 'personalize';
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'zumi-interest-cleanup';
  end if;
end $$;
drop function if exists public.recommend_for_me(text, int);
drop function if exists public.my_interests(text);
drop function if exists public._interest_profile(uuid, uuid);
drop function if exists public._interest_rows(uuid, uuid);
drop function if exists public.track_interest(text, text, uuid, jsonb);
drop function if exists public.merge_device_interests(text);
drop function if exists public.reset_my_interests(text);
drop function if exists public.set_personalize(boolean);
drop table if exists public.interest_events;
alter table public.profiles drop column if exists personalize;
-- app_flags как в 042
create or replace function public.app_flags()
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('promotion', public.promotion_on(), 'ads', public.ads_on(),
                            'wa_verify', public._wa_verify_number(), 'billing', public.billing_on(),
                            'rooms', public.rooms_on(),
                            'chat_stop_words', (select value from app_settings where key = 'chat_stop_words'));
$$;
drop function if exists public.personalize_on();
drop function if exists public._dev(text);
delete from app_settings where key = 'personalize';
