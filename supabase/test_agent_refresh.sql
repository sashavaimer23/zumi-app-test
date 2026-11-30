-- =====================================================================
--  Zumi — обновить витрину Mwila Banda (zumihome.com/mwila-banda)
--  Сайт сам прячет объявления, которые давно не подтверждали («устарели»).
--  Этот скрипт отмечает объявления витрины как подтверждённые сегодня.
--  Можно запускать повторно (например, раз в месяц, пока витрина нужна).
-- =====================================================================

update public.properties
set confirmed_at = now()
where owner_id = (select id from public.profiles where slug = 'mwila-banda')
  and status in ('active', 'pending');

-- проверка: должно быть shown = 14 (или сколько объявлений у витрины)
select count(*) filter (where is_fresh and status = 'active') as shown,
       count(*) as total
from public.property_feed
where owner_id = (select id from public.profiles where slug = 'mwila-banda');
