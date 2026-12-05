-- =====================================================================
--  Zumi — 053: история интересов видна только своему человеку
--
--  Было: служебные функции _interest_rows / _interest_profile мог вызвать кто угодно
--  (даже без входа) и по ID пользователя узнать, какое жильё, где и за сколько он ищет.
--  Стало: вызвать их могут только функции самой базы. Подстройка сайта под человека
--  работает как раньше — приложение обращается к my_interests() и recommend_for_me(),
--  а они берут интересы только текущего человека (auth.uid()) или его устройства.
--
--  Запускать после 052. Можно запускать повторно. Откат — 053_interest_privacy_rollback.sql.
-- =====================================================================

revoke execute on function public._interest_rows(uuid, uuid)    from public, anon, authenticated;
revoke execute on function public._interest_profile(uuid, uuid) from public, anon, authenticated;

-- проверка: оба значения должны быть false
select has_function_privilege('anon', 'public._interest_profile(uuid, uuid)', 'execute') as guest_can_read_others,
       has_function_privilege('authenticated', 'public._interest_profile(uuid, uuid)', 'execute') as user_can_read_others;
