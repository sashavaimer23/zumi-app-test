-- =====================================================================
--  Zumi — откат 053: служебные функции интересов снова доступны всем (как до 053).
-- =====================================================================
grant execute on function public._interest_rows(uuid, uuid)    to public, anon, authenticated;
grant execute on function public._interest_profile(uuid, uuid) to public, anon, authenticated;
