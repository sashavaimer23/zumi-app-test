-- =====================================================================
--  Zumi — откат 046: снова «проверка до публикации» для новых аккаунтов.
--  Самый быстрый способ (без отката функций) — просто выключатель:
--     update public.app_settings set value = 'true' where key = 'premoderation';
--  Этот файл делает то же самое и убирает функции списка «New listings».
--  Колонки team_checked_at / team_checked_by остаются (не мешают).
-- =====================================================================
insert into public.app_settings (key, value) values ('premoderation', 'true')
  on conflict (key) do update set value = 'true';
drop function if exists public.admin_new_listings(int);
drop function if exists public.admin_check_listing(uuid);
select public._premoderation_on() as premoderation_back_on;
