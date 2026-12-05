-- =====================================================================
--  Проверки базы Zumi. Запускаются при каждой сборке (GitHub) после all_in_one.sql.
--  Любая проверка не прошла → сборка останавливается, сайт не обновляется.
--  zt.ok(название, условие)                    — условие должно быть истинным
--  zt.err(название, 'ОЖИДАЕМАЯ_ОШИБКА', 'sql') — команда должна завершиться этой ошибкой
-- =====================================================================
\set ON_ERROR_STOP 1
create schema if not exists zt;
create or replace function zt.ok(label text, cond boolean) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'FAILED: %', label; end if;
  raise notice 'ok  %', label;
end $$;
create or replace function zt.err(label text, expected text, q text) returns void language plpgsql as $$
begin
  begin
    execute q;
  exception when others then
    if sqlerrm not like '%' || expected || '%' then
      raise exception 'FAILED: % — expected %, got: %', label, expected, sqlerrm;
    end if;
    raise notice 'ok  % (refused: %)', label, expected;
    return;
  end;
  raise exception 'FAILED: % — expected error %, but it succeeded', label, expected;
end $$;
grant usage on schema zt to anon, authenticated, service_role;
grant execute on all functions in schema zt to anon, authenticated, service_role;

-- ---------- люди ----------
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-000000000001', 'owner@x.zm',  '{"full_name":"Owner","role":"owner","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-000000000002', 'agent@x.zm',  '{"full_name":"Agent","role":"agent","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-000000000003', 'buyer@x.zm',  '{"full_name":"Buyer","role":"owner","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-000000000004', 'boss@x.zm',   '{"full_name":"Boss"}'),
 ('a0000000-0000-0000-0000-000000000005', 'mod@x.zm',    '{"full_name":"Mod"}');
update profiles set role = 'admin', team_level = 'owner'     where id = 'a0000000-0000-0000-0000-000000000004';
update profiles set role = 'admin', team_level = 'moderator' where id = 'a0000000-0000-0000-0000-000000000005';
update profiles set licence_verified_at = now(), agent_licence_no = 'ZIEA-1' where id = 'a0000000-0000-0000-0000-000000000002';
-- 046: старые проверки написаны для режима «проверка до публикации» — включаем его на время; 046 проверяется в конце
insert into app_settings(key, value) values ('premoderation', 'true') on conflict (key) do update set value = 'true';

select zt.ok('every public table has RLS',
  not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
               where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity));

-- ---------- гость ----------
set role anon;
select zt.err('guest cannot read profiles (phones)', 'permission denied', 'select phone from profiles');
select zt.err('guest cannot read listing phones', 'permission denied', 'select contact_phone from properties');
select zt.ok('guest sees no messages', (select count(*) from messages) = 0);
select zt.ok('guest sees no app feedback', (select count(*) from app_feedback) = 0);
select zt.ok('guest sees no settings', (select count(*) from app_settings) = 0);
select zt.ok('promotion is off by default', (app_flags()->>'promotion')::boolean = false);
select zt.err('guest cannot change settings', 'NOT_ADMIN', $$select admin_set_setting('promotion_enabled','true')$$);
reset role;

-- ---------- публикация: нужен телефон, точка, правильное «что рядом» ----------
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('publishing without a confirmed phone is refused', 'PHONE_REQUIRED', $$
  insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id)
  values (auth.uid(),'House','rent','house',5000,'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas))$$);
reset role;
update profiles set phone_verified_at = now() where id in ('a0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002');
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('unknown "what is nearby" values are refused', 'properties_nearby_ok', $$
  insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id,nearby)
  values (auth.uid(),'House','rent','house',5000,'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas),'{"pool":"lt1"}')$$);
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,nearby,address)
values ('b0000000-0000-0000-0000-000000000001', auth.uid(),'House','rent','house',5000,'SRID=4326;POINT(28.3 -15.4)',
        'active',(select min(id) from areas),'{"shop":"lt1","main_road":"1_3"}','Plot 12');
select zt.ok('first listing goes to review', (select status from properties where id = 'b0000000-0000-0000-0000-000000000001') = 'pending');
select zt.err('documents are no longer accepted', 'row-level security', $$
  insert into verification_requests(user_id,kind,status,consent_at) values (auth.uid(),'identity','pending',now())$$);
reset role;

-- ---------- модерация, скрытие, «ещё доступно?» ----------
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select admin_review_listing('b0000000-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000003', false);
select zt.ok('approved listing is public with nearby', (select nearby->>'shop' from property_feed where id = 'b0000000-0000-0000-0000-000000000001') = 'lt1');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
update properties set status = 'archived' where id = 'b0000000-0000-0000-0000-000000000001';
select zt.ok('owner hide is marked "owner"', (select hidden_by from properties where id = 'b0000000-0000-0000-0000-000000000001') = 'owner');
update properties set hidden_by = 'team' where id = 'b0000000-0000-0000-0000-000000000001';
select zt.ok('owner cannot forge "hidden by team"', (select hidden_by from properties where id = 'b0000000-0000-0000-0000-000000000001') = 'owner');
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-000000000001';
select zt.ok('owner shows it again', (select status from properties where id = 'b0000000-0000-0000-0000-000000000001') = 'active');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select admin_review_listing('b0000000-0000-0000-0000-000000000001', false, 'Fake photos');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.ok('team hide keeps the reason', (select hidden_by || ':' || hidden_reason from properties where id = 'b0000000-0000-0000-0000-000000000001') = 'team:Fake photos');
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-000000000001';
select zt.ok('listing hidden by team goes back to review', (select status from properties where id = 'b0000000-0000-0000-0000-000000000001') = 'pending');
reset role;
update properties set status = 'active', approved_at = now() - interval '40 days' where id = 'b0000000-0000-0000-0000-000000000001';
update properties set confirmed_at = now() - interval '40 days' where id = 'b0000000-0000-0000-0000-000000000001';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.ok('listing not confirmed for 40 days asks the owner', my_listings_to_confirm() = 1);
select zt.ok('and is hidden from search', (select not is_fresh from property_feed where id = 'b0000000-0000-0000-0000-000000000001'));
select answer_still_available('b0000000-0000-0000-0000-000000000001', true);
select zt.ok('"yes, still available" brings it back', my_listings_to_confirm() = 0
  and (select is_fresh from property_feed where id = 'b0000000-0000-0000-0000-000000000001'));
reset role;

-- ---------- чаты: непрочитанные считаются переписками ----------
insert into conversations(id, property_id, buyer_id, seller_id)
values ('c0000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001',
        'a0000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000001');
insert into messages(conversation_id, sender_id, body)
select 'c0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000003', 'hi ' || g from generate_series(1, 5) g;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.ok('5 messages in 1 chat = badge 1', my_unread_count() = 1);
select zt.ok('chat list shows 5 new', (select unread from conversation_list where id = 'c0000000-0000-0000-0000-000000000001') = 5);
select mark_chat_read('c0000000-0000-0000-0000-000000000001');
select zt.ok('opening the chat clears the badge', my_unread_count() = 0);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.ok('other people cannot read the chat', (select count(*) from messages) = 0);
reset role;

-- ---------- продвижение: выключатель ----------
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
reset role;
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,approved_at)
values ('b0000000-0000-0000-0000-000000000002','a0000000-0000-0000-0000-000000000002','Flat','rent','apartment',8000,
        'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas),now());
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-000000000002';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.err('campaign cannot start while promotion is off', 'PROMOTION_OFF', $$
  insert into campaigns(owner_id,property_id,advertiser,placement,starts_on,ends_on,status)
  values (auth.uid(),'b0000000-0000-0000-0000-000000000002','Agent','search_top',current_date,current_date+3,'active')$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select zt.err('moderator cannot switch promotion', 'OWNER_ONLY', $$select admin_set_setting('promotion_enabled','true')$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_set_setting('promotion_enabled', 'true');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
insert into campaigns(owner_id,property_id,advertiser,placement,starts_on,ends_on,status)
values (auth.uid(),'b0000000-0000-0000-0000-000000000002','Agent','search_top',current_date,current_date+3,'active');
select zt.ok('campaign starts when promotion is on', (select count(*) from campaigns) = 1);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_set_setting('promotion_enabled', 'false');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000003', false);
select zt.ok('when off nobody else sees campaigns', (select count(*) from campaigns) = 0);
reset role;

-- ---------- отзывы о приложении ----------
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select send_app_feedback(2, array['slow','not-a-code'], 'Slow on 3G', 'web', '1.0', 'device-1');
select zt.err('one feedback per device per day', 'TOO_MANY_REQUESTS',
  $$select send_app_feedback(5, null, null, 'web', '1.0', 'device-1')$$);
reset role;
select zt.ok('unknown issue codes are dropped', (select issues = array['slow'] from app_feedback limit 1));
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select zt.err('only the owner reads feedback', 'OWNER_ONLY', $$select owner_app_feedback(30)$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.ok('owner sees the feedback', (owner_app_feedback(30)->>'count')::int = 1);
reset role;

-- ---------- сроки хранения ----------
insert into auth.users(id, email) values ('a0000000-0000-0000-0000-000000000009', 'banned@x.zm');
update profiles set banned_at = now() - interval '3 years' where id = 'a0000000-0000-0000-0000-000000000009';
insert into phone_reveals(user_id, created_at) values ('a0000000-0000-0000-0000-000000000003', now() - interval '2 years');
select cleanup_retention();
select zt.ok('accounts banned 2+ years ago are deleted', not exists (select 1 from auth.users where id = 'a0000000-0000-0000-0000-000000000009'));
select zt.ok('phone views older than 1 year are deleted', not exists (select 1 from phone_reveals where created_at < now() - interval '1 year'));
set role authenticated;
select zt.err('app users cannot run the cleanup', 'permission denied', 'select cleanup_retention()');
reset role;

-- ---------- лимиты объявлений ----------
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-000000000011', 'agent2@x.zm', '{"full_name":"Agent Two","role":"agent"}');
select zt.ok('owner: 3 free listings', (select allowed from listing_quota('a0000000-0000-0000-0000-000000000001')) = 3);
select zt.ok('agent without a checked licence: 10', (select allowed from listing_quota('a0000000-0000-0000-0000-000000000011')) = 10);
select zt.ok('agent with a checked licence: 15', (select allowed from listing_quota('a0000000-0000-0000-0000-000000000002')) = 15);
update profiles set extra_listing_slots = 3 where id = 'a0000000-0000-0000-0000-000000000002';
select zt.ok('bought slots are added on top', (select allowed from listing_quota('a0000000-0000-0000-0000-000000000002')) = 18);

-- ---------- рекламные баннеры: выключатель ----------
insert into ads(id, advertiser, title, placement, image_url, target_type, target, starts_on, ends_on, status)
values ('d0000000-0000-0000-0000-000000000001', 'Shop', 'Test ad', 'home_hero', 'https://x/a.jpg', 'link', 'x.zm',
        current_date, current_date + 5, 'active');
select set_config('request.jwt.claim.sub', '', false);   -- гость: без входа
set role anon;
select zt.ok('banners are off by default', (app_flags()->>'ads')::boolean = false and (select count(*) from ads) = 0);
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select zt.err('moderator cannot switch banners', 'OWNER_ONLY', $$select admin_set_setting('ads_enabled','true')$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.ok('owner still sees prepared banners', (select count(*) from ads) = 1);
select admin_set_setting('ads_enabled', 'true');
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select zt.ok('banners shown after the owner switch', (app_flags()->>'ads')::boolean and (select count(*) from ads) = 1);
reset role;

-- ---------- вход через Google: завершить регистрацию ----------
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-000000000021', 'g@gmail.com', '{"full_name":"Gina"}');
insert into auth.identities(user_id, provider) values ('a0000000-0000-0000-0000-000000000021', 'google');
update profiles set phone_verified_at = now() where id = 'a0000000-0000-0000-0000-000000000021';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000021', false);
select zt.ok('google account must finish sign-up', (my_verification()->>'needs_onboarding')::boolean);
select zt.err('google account cannot post before consent', 'FINISH_SIGNUP', $$
  insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id)
  values (auth.uid(),'House','rent','house',5000,'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas))$$);
select zt.err('consent is required', 'TERMS_REQUIRED', $$select complete_signup('agent','Gina','+260971234567',null,false,false)$$);
select complete_signup('agent', 'Gina Z', '+260971234567', 'ZIEA-1', true, false);
select zt.ok('sign-up finished', not (my_verification()->>'needs_onboarding')::boolean);
select zt.err('finish sign-up only once', 'ALREADY_DONE', $$select complete_signup('owner','X','+260971234567',null,true,false)$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.ok('email accounts never see the extra step', not (my_verification()->>'needs_onboarding')::boolean);
reset role;
select zt.ok('google account saved as agent with consent',
  (select role = 'agent' and terms_accepted_at is not null from profiles where id = 'a0000000-0000-0000-0000-000000000021'));

-- ---------- подтверждение номера через WhatsApp ----------
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('WhatsApp check is off until a number is set', app_flags()->>'wa_verify' is null);
update app_settings set value = '+1 555 163 7510' where key = 'whatsapp_verify_number';
select zt.ok('number shown to the app', app_flags()->>'wa_verify' = '15551637510');
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-000000000031', 'wa@x.zm', '{"full_name":"Wa User","terms_accepted":"true"}');
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000031', false);
create temp table wa_t as select start_whatsapp_verification()->>'code' as code;
grant select on wa_t to service_role;
select zt.ok('code has 6 digits', (select code ~ '^[0-9]{6}$' from wa_t));
select zt.err('app cannot confirm codes itself', 'permission denied',
  $$select confirm_whatsapp_code('Zumi code 000000', '260971110000')$$);
reset role;
set role service_role;
select zt.ok('wrong code is rejected', confirm_whatsapp_code('Zumi code 999999x', '260971110000') in ('expired','unknown'));
select zt.ok('message from WhatsApp confirms the number',
  confirm_whatsapp_code('Zumi code ' || (select code from wa_t), '260971110000') = 'ok');
select zt.ok('a code works only once', confirm_whatsapp_code('Zumi code ' || (select code from wa_t), '260971110000') = 'expired');
reset role;
select zt.ok('sender number is saved as confirmed',
  (select phone = '+260971110000' and phone_verified_at is not null and phone_verify_channel = 'whatsapp'
     from profiles where id = 'a0000000-0000-0000-0000-000000000031'));
update wa_verify_codes set used_at = null, expires_at = now() + interval '5 minutes', user_id = 'a0000000-0000-0000-0000-000000000011'
 where code = (select code from wa_t);
set role service_role;
select zt.ok('one number — one account', confirm_whatsapp_code('Zumi code ' || (select code from wa_t), '+260 97 111 0000') = 'taken');
reset role;
drop table wa_t;

-- ---------- платные функции ----------
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id)
values ('b0000000-0000-0000-0000-000000000099','a0000000-0000-0000-0000-000000000002','Agent house','rent','house',9000,
        'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas));
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-000000000099';
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('paid features are off by default', not (app_flags()->>'billing')::boolean);
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.err('nothing can be bought while OFF', 'BILLING_OFF', $$select create_order('boost_7d','b0000000-0000-0000-0000-000000000099')$$);
select zt.ok('price list is public', (select count(*) from price_list where active) >= 10);
select zt.err('app cannot give itself a plan', 'permission denied', $$select mark_order_paid('Z-X','manual','x')$$);
update profiles set plan = 'agency', plan_until = now() + interval '1 year', boost_credits = 99 where id = auth.uid();
reset role;
select zt.ok('plan fields cannot be changed from the app',
  (select plan is null and boost_credits = 0 from profiles where id = 'a0000000-0000-0000-0000-000000000002'));
-- владелец включает
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select zt.err('only the owner switches paid features', 'OWNER_ONLY', $$select admin_set_setting('billing_enabled','true')$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_set_setting('billing_enabled', 'true');
select admin_set_setting('manual_payment_info', 'Airtel Money 097 000 0000 (Zumi). Reference: your order code.');
select zt.ok('switch ON also shows promotion', (app_flags()->>'billing')::boolean and (app_flags()->>'promotion')::boolean);
-- агент покупает буст, ждёт ручного подтверждения
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
create temp table bo as select create_order('boost_7d', 'b0000000-0000-0000-0000-000000000099', '0971234567') as r;
grant select on bo to service_role;
select zt.ok('order waits for payment with payment info',
  (select r->>'status' = 'pending' and r->>'mode' = 'manual' and r->>'payment_info' like 'Airtel%' and r->>'ref' like 'Z-%' from bo));
select zt.err('cannot boost someone else''s listing', 'NOT_YOUR_LISTING',
  $$select create_order('boost_7d', 'b0000000-0000-0000-0000-000000000001')$$);
select zt.ok('not boosted before payment',
  (select promoted_until is null from properties where id = 'b0000000-0000-0000-0000-000000000099'));
-- владелец подтверждает перевод
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_mark_order((select (r->>'id')::uuid from bo), 'paid', 'Airtel ref 123');
select zt.ok('paid order switches the boost on',
  (select promoted_until > now() + interval '6 days' from properties where id = 'b0000000-0000-0000-0000-000000000099'));
select zt.ok('order marked done', (select status = 'paid' and fulfilled_at is not null from orders where id = (select (r->>'id')::uuid from bo)));
select zt.ok('owner sees revenue', (admin_billing_status()->>'revenue_30d')::numeric = 60);
-- тариф Pro через «провайдера» (автоматическая оплата)
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
create temp table po as select create_order('plan_pro_m', null, '+260971234567') as r;
grant select on po to service_role;
reset role;
set role service_role;
select zt.ok('provider confirms payment', mark_order_paid((select r->>'ref' from po), 'airtel_money', 'AT-1') = 'ok');
select zt.ok('second confirmation is ignored', mark_order_paid((select r->>'ref' from po), 'airtel_money', 'AT-1') = 'already');
reset role;
select zt.ok('Pro gives 50 listings and 2 boosts',
  (select allowed from listing_quota('a0000000-0000-0000-0000-000000000002')) >= 50
  and (select boost_credits = 2 and plan = 'pro' from profiles where id = 'a0000000-0000-0000-0000-000000000002'));
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select use_boost_credit('b0000000-0000-0000-0000-000000000099');
select zt.err('free campaigns are off while paid features are on', 'USE_BOOST', $$
  insert into campaigns(owner_id, property_id, advertiser, placement, starts_on, ends_on)
  values (auth.uid(), 'b0000000-0000-0000-0000-000000000099', 'Agent', 'home_featured', current_date, current_date + 3)$$);
create temp table fo as select create_order('featured_7d', 'b0000000-0000-0000-0000-000000000099') as r;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_mark_order((select (r->>'id')::uuid from fo), 'paid', null);
select zt.ok('paid Featured starts a home campaign',
  (select fulfilled_at is not null from orders where id = (select (r->>'id')::uuid from fo))
  and exists (select 1 from campaigns where property_id = 'b0000000-0000-0000-0000-000000000099' and placement = 'home_featured'));
drop table fo;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.ok('boost credit used', (my_billing()->>'boost_credits')::int = 1 and my_billing()->>'plan' = 'pro');
-- собственник: Featured только агентам; доп. место — можно
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('featured is for agents', 'AGENTS_ONLY', $$select create_order('featured_7d','b0000000-0000-0000-0000-000000000001')$$);
create temp table so as select create_order('slot_1') as r;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_mark_order((select (r->>'id')::uuid from so), 'paid', null);
reset role;
select zt.ok('extra listing slot added for 30 days',
  (select allowed from listing_quota('a0000000-0000-0000-0000-000000000001')) = 4);
-- тариф арендодателя: только собственникам
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.err('agents cannot buy the landlord plan', 'OWNERS_ONLY', $$select create_order('plan_landlord_m')$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('owners cannot buy agent plans', 'AGENTS_ONLY', $$select create_order('plan_pro_3m')$$);
create temp table lo as select create_order('plan_landlord_3m') as r;
select zt.ok('landlord 3 months costs K200', (select (r->>'amount')::numeric = 200 from lo));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_mark_order((select (r->>'id')::uuid from lo), 'paid', null);
reset role;
select zt.ok('landlord plan: 10 listings (+1 bought slot) for 3 months',
  (select allowed from listing_quota('a0000000-0000-0000-0000-000000000001')) = 11
  and (select plan = 'landlord' and plan_until > now() + interval '90 days' and boost_credits = 3
         from profiles where id = 'a0000000-0000-0000-0000-000000000001'));
drop table lo;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_set_setting('billing_enabled', 'false');
reset role;
drop table bo; drop table po; drop table so;

-- ---------- служебные функции закрыты ----------
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select zt.err('guests cannot run cleanups', 'permission denied', $$select cleanup_feedback()$$);
select zt.err('guests cannot cancel orders in bulk', 'permission denied', $$select cleanup_orders()$$);
reset role;

-- ---------- Rooms & budget ----------
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('rooms section is off by default', not (app_flags()->>'rooms')::boolean);
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('people cannot post rooms while the section is off', 'ROOMS_OFF', $$
  insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id,room_info)
  values (auth.uid(),'Room','rent','room',900,'SRID=4326;POINT(28.31234 -15.41234)','active',(select min(id) from areas),
          '{"kind":"room","bathroom":"shared"}')$$);
reset role;
select set_config('request.jwt.claim.sub', '', false);   -- как в SQL Editor
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,room_info)
values ('b0000000-0000-0000-0000-0000000000f1','a0000000-0000-0000-0000-000000000002','Room in Kalingalinga','sale','room',900,
        'SRID=4326;POINT(28.31234 -15.41234)','active',(select min(id) from areas),
        '{"kind":"boys_quarters","bathroom":"own","kitchen":"shared","water":"borehole","power":"own_prepaid","wall":true}');
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-0000000000f1';
select zt.ok('rooms are always for rent', (select deal_type from properties where id = 'b0000000-0000-0000-0000-0000000000f1') = 'rent');
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select zt.ok('guests do not see rooms while off', not exists (select 1 from property_feed where property_type = 'room'));
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select zt.ok('team sees rooms while off', exists (select 1 from property_feed where property_type = 'room'));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_set_setting('rooms_enabled', 'true');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('room details are checked', 'properties_room_info_ok', $$
  insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id,room_info)
  values (auth.uid(),'Room','rent','room',900,'SRID=4326;POINT(28.31234 -15.41234)','active',(select min(id) from areas),
          '{"kind":"palace"}')$$);
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select zt.ok('demo rooms are there for the preview', (select count(*) from property_feed where property_type = 'room' and is_demo) >= 4);
select zt.ok('compounds are added as areas', (select count(*) from areas where kind = 'compound') >= 8);
select zt.ok('guests see rooms when on, with approximate place',
  (select abs(lat * 100 - round(lat * 100)) < 1e-6 and abs(lng * 100 - round(lng * 100)) < 1e-6
     from property_feed where id = 'b0000000-0000-0000-0000-0000000000f1'));
select zt.ok('room details are shown', (select room_info->>'water' = 'borehole' from property_feed where id = 'b0000000-0000-0000-0000-0000000000f1'));
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', false);
select zt.ok('owner sees the exact place',
  (select round(lat::numeric, 5) = -15.41234 from property_feed where id = 'b0000000-0000-0000-0000-0000000000f1'));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_set_setting('rooms_enabled', 'false');
reset role;
select zt.ok('rooms are not counted in area prices',
  (select listings_count from area_stats where id = (select min(id) from areas))
  = (select count(*) from properties p where p.area_id = (select min(id) from areas) and p.status = 'active'
       and p.property_type <> 'room' and (p.is_demo or coalesce(p.confirmed_at, p.created_at) > now() - interval '60 days')));
delete from properties where id = 'b0000000-0000-0000-0000-0000000000f1';

-- ---------- письма-уведомления ----------
update auth.users set email_confirmed_at = now() where email like '%@x.zm';
select set_config('request.jwt.claim.sub', '', false);
insert into conversations(id, property_id, buyer_id, seller_id, last_message_at)
values ('c0000000-0000-0000-0000-0000000000e1', null, 'a0000000-0000-0000-0000-000000000003',
        'a0000000-0000-0000-0000-000000000001', now());
insert into messages(conversation_id, sender_id, body, created_at) values
 ('c0000000-0000-0000-0000-0000000000e1', 'a0000000-0000-0000-0000-000000000003', 'Hi, is it still free?', now() - interval '3 minutes');
set role anon;
select zt.err('guests cannot read the email queue', 'permission denied', $$select email_due(10)$$);
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('people cannot read the email queue', 'permission denied', $$select email_due(10)$$);
select zt.err('people cannot mark emails', 'permission denied',
  $$select email_mark(auth.uid(), 'chat', gen_random_uuid(), true)$$);
select zt.ok('email alerts are on by default', my_email_alerts());
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role service_role;
select zt.ok('fresh message waits 10 minutes before an email',
  not exists (select 1 from jsonb_array_elements(email_due(50)) e where e->>'kind' = 'chat'));
reset role;
update messages set created_at = now() - interval '15 minutes' where conversation_id = 'c0000000-0000-0000-0000-0000000000e1';
set role service_role;
select zt.ok('unread message older than 10 minutes → email to the seller',
  exists (select 1 from jsonb_array_elements(email_due(50)) e
           where e->>'kind' = 'chat' and e->>'email' = 'owner@x.zm' and e->'data'->>'from' = 'Buyer'
             and (e->'data'->>'count')::int = 1 and length(e->>'token') = 32));
select zt.ok('the writer does not get an email about own message',
  not exists (select 1 from jsonb_array_elements(email_due(50)) e where e->>'kind' = 'chat' and e->>'email' = 'buyer@x.zm'));
select email_mark('a0000000-0000-0000-0000-000000000001', 'chat', 'c0000000-0000-0000-0000-0000000000e1', true);
select zt.ok('only one email per unread chat',
  not exists (select 1 from jsonb_array_elements(email_due(50)) e where e->>'kind' = 'chat'));
select zt.ok('unsubscribe link needs the right token',
  not email_unsubscribe('a0000000-0000-0000-0000-000000000001', 'wrong'));
reset role;
-- прочитал, потом новое сообщение → снова письмо
insert into chat_reads(conversation_id, user_id, read_at)
values ('c0000000-0000-0000-0000-0000000000e1', 'a0000000-0000-0000-0000-000000000001', now() - interval '14 minutes');
insert into messages(conversation_id, sender_id, body, created_at) values
 ('c0000000-0000-0000-0000-0000000000e1', 'a0000000-0000-0000-0000-000000000003', 'Can I view on Saturday?', now() - interval '12 minutes');
update email_log set sent_at = now() - interval '20 minutes' where kind = 'chat';
set role service_role;
select zt.ok('after reading, a new message gets a new email',
  exists (select 1 from jsonb_array_elements(email_due(50)) e
           where e->>'kind' = 'chat' and e->'data'->>'snippet' = 'Can I view on Saturday?'));
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select set_marketing('alerts', false);
select zt.ok('people can turn email alerts off', not my_email_alerts());
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role service_role;
select zt.ok('no emails after turning off',
  not exists (select 1 from jsonb_array_elements(email_due(50)) e where e->>'email' = 'owner@x.zm'));
reset role;
update profiles set email_alerts_off_at = null where id = 'a0000000-0000-0000-0000-000000000001';
set role service_role;
select zt.ok('unsubscribe link works',
  email_unsubscribe('a0000000-0000-0000-0000-000000000001', _email_token('a0000000-0000-0000-0000-000000000001')));
reset role;
select zt.ok('unsubscribed → alerts off',
  (select email_alerts_off_at is not null from profiles where id = 'a0000000-0000-0000-0000-000000000001'));
update profiles set email_alerts_off_at = null where id = 'a0000000-0000-0000-0000-000000000001';
-- «Still available?»
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,created_at)
values ('b0000000-0000-0000-0000-0000000000e2','a0000000-0000-0000-0000-000000000002','Old house','rent','house',5000,
        'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas), now() - interval '40 days');
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-0000000000e2';
update properties set confirmed_at = now() - interval '32 days', approved_at = now() - interval '40 days'
 where id = 'b0000000-0000-0000-0000-0000000000e2';
set role service_role;
select zt.ok('owner is asked by email to confirm an old listing',
  exists (select 1 from jsonb_array_elements(email_due(50)) e
           where e->>'kind' = 'confirm' and e->>'email' = 'agent@x.zm' and (e->'data'->>'hide_in')::int = 1 and (e->'data'->>'count')::int >= 1));
reset role;
delete from properties where id = 'b0000000-0000-0000-0000-0000000000e2';
delete from conversations where id = 'c0000000-0000-0000-0000-0000000000e1';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.ok('owner sees email status', admin_email_status() ? 'sent_24h');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.ok('others do not see email status', admin_email_status() is null);
reset role;

-- ---------- бизнес-модель: дом на несколько квартир, жалоба «это агент», подозрительные, напоминание ----------
select set_config('request.jwt.claim.sub', '', false);
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,units_total,units_available)
values ('b0000000-0000-0000-0000-0000000000e3','a0000000-0000-0000-0000-000000000001','Block of flats','rent','apartment',4000,
        'SRID=4326;POINT(28.32 -15.42)','active',(select min(id) from areas),6,2);
update properties set status = 'active' where id = 'b0000000-0000-0000-0000-0000000000e3';
set role anon;
select zt.ok('feed shows free units of a building',
  (select units_total = 6 and units_available = 2 from property_feed where id = 'b0000000-0000-0000-0000-0000000000e3'));
reset role;
select zt.err('free units cannot exceed the total', 'properties_units_ok',
  $$update properties set units_available = 7 where id = 'b0000000-0000-0000-0000-0000000000e3'$$);
select zt.err('a building needs at least 2 units', 'properties_units_ok',
  $$update properties set units_total = 1, units_available = 1 where id = 'b0000000-0000-0000-0000-0000000000e3'$$);
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000003', false);
insert into listing_reports(property_id, reporter_id, reason)
values ('b0000000-0000-0000-0000-0000000000e3', auth.uid(), 'agent_as_owner');
select zt.ok('people can report "this is an agent"', true);
select zt.ok('only the team sees suspect owners', not exists (select 1 from admin_suspect_owners()));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.ok('team sees the reported "owner"',
  exists (select 1 from admin_suspect_owners() where user_id = 'a0000000-0000-0000-0000-000000000001' and agent_reports = 1));
reset role;
delete from properties where id = 'b0000000-0000-0000-0000-0000000000e3';
update profiles set plan_until = now() + interval '3 days' where id = 'a0000000-0000-0000-0000-000000000001';
set role service_role;
select zt.ok('reminder 5 days before the plan ends',
  exists (select 1 from jsonb_array_elements(email_due(50)) e
           where e->>'kind' = 'plan_ending' and e->>'email' = 'owner@x.zm' and e->'data'->>'plan' = 'landlord'
             and (e->'data'->>'days')::int = 3));
select email_mark('a0000000-0000-0000-0000-000000000001', 'plan_ending', 'a0000000-0000-0000-0000-000000000001', true);
select zt.ok('only one reminder',
  not exists (select 1 from jsonb_array_elements(email_due(50)) e where e->>'kind' = 'plan_ending'));
reset role;

-- ---------- агентства ----------
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-0000000000a6', 'agency@x.zm',
  '{"full_name":"Boss Agent","role":"agency","agency_name":"Copper Homes","firm_licence_no":"ZIEA-F-9","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000a7', 'staff@x.zm', '{"full_name":"Staff","role":"agent","terms_accepted":true}');
select zt.ok('signing up as Agency creates the agency',
  (select p.role = 'agent' and a.name = 'Copper Homes' and a.firm_licence_no = 'ZIEA-F-9' and p.agency_name = 'Copper Homes'
     from profiles p join agencies a on a.id = p.agency_id where p.id = 'a0000000-0000-0000-0000-0000000000a6'));
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000a7', false);
select zt.err('nobody can put themselves into an agency', 'USE_INVITE',
  $$update profiles set agency_id = (select id from agencies limit 1) where id = auth.uid()$$);
select zt.err('only agency owners make invites', 'NOT_AGENCY_OWNER', $$select agency_invite()$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000a6', false);
create temp table inv as select agency_invite() as code;
grant select on inv to authenticated;
select zt.ok('agency has 25 shared free listings', (select allowed from listing_quota(auth.uid())) = 25);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', false);
select zt.err('owners cannot join an agency', 'AGENTS_ONLY', $$select join_agency((select code from inv))$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000a7', false);
select zt.ok('invite shows the agency name before joining',
  (select agency_invite_info((select code from inv))->>'name') = 'Copper Homes');
select join_agency((select code from inv));
select zt.ok('agent joined by invite', (select agency_name = 'Copper Homes' from profiles where id = auth.uid()));
select zt.err('an invite works once', 'ALREADY_IN_AGENCY', $$select join_agency((select code from inv))$$);
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id) values
 ('a0000000-0000-0000-0000-0000000000a7','Staff house','rent','house',5000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas)),
 ('a0000000-0000-0000-0000-0000000000a6','Boss house','rent','house',6000,'SRID=4326;POINT(28.32 -15.41)','active',(select min(id) from areas));
update properties set status = 'active' where owner_id in ('a0000000-0000-0000-0000-0000000000a6', 'a0000000-0000-0000-0000-0000000000a7');
select zt.ok('the limit is shared: both agents see 2 of 25 used',
  (select used = 2 and allowed = 25 from listing_quota('a0000000-0000-0000-0000-0000000000a7'))
  and (select used = 2 from listing_quota('a0000000-0000-0000-0000-0000000000a6')));
update app_settings set value = 'true' where key = 'billing_enabled';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000a7', false);
select zt.err('staff cannot buy their own plan', 'ASK_AGENCY_OWNER', $$select create_order('plan_pro_m')$$);
reset role;
update app_settings set value = 'false' where key = 'billing_enabled';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select admin_verify_agency((select agency_id from profiles where id = 'a0000000-0000-0000-0000-0000000000a6'), true);
select zt.ok('verified firm: still 25 shared listings', (select allowed from listing_quota('a0000000-0000-0000-0000-0000000000a7')) = 25);
select zt.ok('team sees agencies to check', exists (select 1 from admin_agencies() where name = 'Copper Homes' and members = 2));
select set_config('request.jwt.claim.sub', '', false);
reset role;
set role anon;
select zt.ok('agency page is public: 2 agents, 2 listings, firm number hidden',
  (select (j->>'active_listings')::int = 2 and jsonb_array_length(j->'members') = 2 and j->>'firm_licence_no' is null
            and (j->>'verified')::boolean
     from (select agency_page(agency_id) as j from profiles where id = 'a0000000-0000-0000-0000-0000000000a6') x));
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000a6', false);
select update_agency('Copper Homes Ltd', 'ZIEA-F-10', null, 'Lusaka homes since 2015');
select zt.ok('renamed agency: staff show the new name; new firm number needs a new check',
  (select agency_name = 'Copper Homes Ltd' from profiles where id = 'a0000000-0000-0000-0000-0000000000a7')
  and (select allowed from listing_quota(auth.uid())) = 25);
select zt.err('agency owner cannot leave', 'OWNER_CANNOT_LEAVE', $$select leave_agency()$$);
select agency_remove_member('a0000000-0000-0000-0000-0000000000a7');
select zt.ok('removed agent: own limit again, no agency name',
  (select agency_id is null and agency_name is null from profiles where id = 'a0000000-0000-0000-0000-0000000000a7')
  and (select used = 1 and allowed = 10 from listing_quota('a0000000-0000-0000-0000-0000000000a7')));
reset role;
drop table inv;
delete from properties where owner_id in ('a0000000-0000-0000-0000-0000000000a6', 'a0000000-0000-0000-0000-0000000000a7');

-- ---------- смена типа аккаунта ----------
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-0000000000b1', 'switch@x.zm', '{"full_name":"Switcher","role":"owner","terms_accepted":true}');
insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id) values
 ('a0000000-0000-0000-0000-0000000000b1','My flat','rent','apartment',3000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas));
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000b1', false);
select become_agent('ZIEA-777');
select zt.ok('owner becomes an agent by themselves; listings now say Agent',
  (select role = 'agent' and agent_licence_no = 'ZIEA-777' from profiles where id = auth.uid())
  and not exists (select 1 from properties where owner_id = auth.uid() and listed_by <> 'agent'));
select zt.err('people cannot change their type back', 'FORBIDDEN', $$select admin_set_account_type('switch@x.zm', 'owner')$$);
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.ok('team can switch an agent back to owner', admin_set_account_type('switch@x.zm', 'owner') = 'agent → owner');
select zt.ok('listings follow the account type',
  not exists (select 1 from properties where owner_id = 'a0000000-0000-0000-0000-0000000000b1' and listed_by <> 'owner'));
select zt.err('team accounts are not switched here', 'TEAM_ACCOUNT', $$select admin_set_account_type('boss@x.zm', 'agent')$$);
reset role;
delete from properties where owner_id = 'a0000000-0000-0000-0000-0000000000b1';

-- ---------- 037: новые аккаунты и «уже сдан» ----------
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-0000000000c1', 'fresh@x.zm', '{"full_name":"Fresh","role":"agent","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000c2', 'r1@x.zm', '{"full_name":"R1","role":"owner","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000c3', 'r2@x.zm', '{"full_name":"R2","role":"owner","terms_accepted":true}');
insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id,approved_at,listed_by)
select 'a0000000-0000-0000-0000-0000000000c1','Old '||g,'rent','house',5000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),now(),'agent'
  from generate_series(1,2) g;
update properties set status = 'active', approved_at = now() where owner_id = 'a0000000-0000-0000-0000-0000000000c1';
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000c1','a0000000-0000-0000-0000-0000000000c1','Third','rent','house',5000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'agent');
select zt.ok('new account (under 14 days): 3rd listing still goes to review',
  (select status from properties where id = 'b0000000-0000-0000-0000-0000000000c1') = 'pending');
update profiles set created_at = now() - interval '20 days' where id = 'a0000000-0000-0000-0000-0000000000c1';
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000c9','a0000000-0000-0000-0000-0000000000c1','Fourth-a','rent','house',5000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'agent');
select zt.ok('042: 20-day account without checked phone still goes to review',
  (select status from properties where id = 'b0000000-0000-0000-0000-0000000000c9') = 'pending');
delete from properties where id = 'b0000000-0000-0000-0000-0000000000c9';
update profiles set created_at = now() - interval '40 days', phone = '+260 96 5550404', phone_verified_at = now()
 where id = 'a0000000-0000-0000-0000-0000000000c1';
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000c2','a0000000-0000-0000-0000-0000000000c1','Fourth','rent','house',5000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'agent');
select zt.ok('trusted account (phone checked, 30+ days, no confirmed reports): published at once',
  (select status = 'active' and approved_at is not null from properties where id = 'b0000000-0000-0000-0000-0000000000c2'));
update properties set confirmed_at = now() - interval '1 day' where id = 'b0000000-0000-0000-0000-0000000000c2';
insert into listing_reports(property_id, reporter_id, reason) values
 ('b0000000-0000-0000-0000-0000000000c2','a0000000-0000-0000-0000-0000000000c2','not_available');
select zt.ok('one "not available" report changes nothing',
  (select confirmed_at > now() - interval '2 days' from properties where id = 'b0000000-0000-0000-0000-0000000000c2'));
insert into listing_reports(property_id, reporter_id, reason) values
 ('b0000000-0000-0000-0000-0000000000c2','a0000000-0000-0000-0000-0000000000c3','not_available');
select zt.ok('two people say "not available": owner is asked now, listing still visible',
  (select status = 'active' and confirmed_at <= now() - interval '7 days' and is_fresh
     from property_feed where id = 'b0000000-0000-0000-0000-0000000000c2'));
update properties set advance_months = 3 where id = 'b0000000-0000-0000-0000-0000000000c2';
select zt.ok('upfront months are in the feed', (select advance_months = 3 from property_feed where id = 'b0000000-0000-0000-0000-0000000000c2'));
select zt.err('upfront months only for rent', 'properties_advance_ok', $$update properties set deal_type = 'sale' where id = 'b0000000-0000-0000-0000-0000000000c2'$$);
delete from properties where owner_id = 'a0000000-0000-0000-0000-0000000000c1';

-- ---------- 038: каталог агента ----------
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-0000000000d1', 'jb@x.zm', '{"full_name":"John Banda","role":"agent","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000d2', 'jb2@x.zm', '{"full_name":"John Banda","role":"agent","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000d3', 'own@x.zm', '{"full_name":"Olga Owner","role":"owner","terms_accepted":true}');
update profiles set phone = '+260 96 5550101', phone_verified_at = now() where id = 'a0000000-0000-0000-0000-0000000000d1';
update profiles set phone = '+260 96 5550202', phone_verified_at = now() where id = 'a0000000-0000-0000-0000-0000000000d3';
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000d1', false);
set role authenticated;
select zt.ok('catalog: address made from name', (select public.my_catalog()->>'slug') = 'john-banda');
reset role;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000d2', false);
set role authenticated;
select zt.ok('catalog: same name gets -2', (select public.my_catalog()->>'slug') = 'john-banda-2');
select zt.err('catalog: taken address refused', 'SLUG_TAKEN', $$select public.set_my_catalog('john-banda', null, null, true)$$);
select zt.err('catalog: site address refused', 'SLUG_RESERVED', $$select public.set_my_catalog('agents', null, null, true)$$);
select zt.err('catalog: bad address refused', 'BAD_SLUG', $$select public.set_my_catalog('Jo hn!', null, null, true)$$);
select zt.ok('catalog: own address saved', public.set_my_catalog('Lusaka-Homes', 'Homes in Lusaka', 'Ibex Hill, Woodlands', true) = 'lusaka-homes');
reset role;
set role anon;
select zt.ok('047: catalog page has WhatsApp/Call buttons, but the number is not in the page',
  (select (public.catalog_page('john-banda')->>'contact') is null and (public.catalog_page('john-banda')->>'has_contact')::boolean));
select zt.ok('047: the number comes only on tap', public.catalog_go('john-banda', 'wa', null, '1.2.3.4') = '260965550101');
select zt.ok('047: no number when phone not checked', public.catalog_go('lusaka-homes', 'wa', null, '1.2.3.4') is null);
select public.catalog_go('john-banda', 'call', null, '9.9.9.9') from generate_series(1, 30);
select zt.err('047: one address cannot collect numbers in bulk', 'TOO_MANY',
  $q$select public.catalog_go('john-banda', 'call', null, '9.9.9.9')$q$);
select zt.ok('catalog page: no number when phone not checked',
  (select (public.catalog_page('lusaka-homes')->>'contact') is null and public.catalog_page('lusaka-homes')->>'areas' = 'Ibex Hill, Woodlands'));
select public.catalog_seen('john-banda'); select public.catalog_seen('john-banda');
reset role;
select zt.ok('catalog views counted', (select n from catalog_views where profile_id = 'a0000000-0000-0000-0000-0000000000d1') = 2);
update profiles set slug = 'olga-owner' where id = 'a0000000-0000-0000-0000-0000000000d3';
select zt.ok('owner number is never public', (select public.catalog_page('olga-owner')->>'contact') is null);
select zt.ok('anon cannot read slug column directly', not has_column_privilege('anon', 'public.profiles', 'catalog_public_contact', 'select'));

-- ---------- 039: карточка автора для лёгкой страницы ----------
set role anon;
select zt.ok('047: owner card says there are buttons, without the number',
  (select (public.owner_card('a0000000-0000-0000-0000-0000000000d1')->>'has_contact')::boolean
      and public.owner_card('a0000000-0000-0000-0000-0000000000d1')->>'contact' is null));
select zt.ok('owner card: owner number never shown', (select public.owner_card('a0000000-0000-0000-0000-0000000000d3')->>'contact') is null);
reset role;
update profiles set slug = null where id = 'a0000000-0000-0000-0000-0000000000d1';
select zt.ok('owner card: agent without catalogue — no number', (select public.owner_card('a0000000-0000-0000-0000-0000000000d1')->>'contact') is null);

-- ---------- 040: «ищу жильё» ----------
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-0000000000e1', 'seek@x.zm', '{"full_name":"Seeker","role":"seeker","terms_accepted":true}');
select zt.ok('seeker: account created as owner + seeker, no phone needed',
  (select role = 'owner' and is_seeker and phone is null from profiles where id = 'a0000000-0000-0000-0000-0000000000e1'));
update profiles set phone = '+260 96 5550303', phone_verified_at = now() where id = 'a0000000-0000-0000-0000-0000000000e1';
insert into properties(owner_id,title,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('a0000000-0000-0000-0000-0000000000e1','My flat','rent','apartment',3000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'owner');
select zt.ok('seeker: first listing makes them an owner',
  (select not is_seeker from profiles where id = 'a0000000-0000-0000-0000-0000000000e1'));
delete from properties where owner_id = 'a0000000-0000-0000-0000-0000000000e1';

-- ---------- 041: приглашения ----------
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000d2', false);
set role authenticated;
create temp table if not exists t_inv as select public.my_invite()->>'code' as code;
reset role;
select zt.ok('invite: code made', (select length(code) = 6 from t_inv));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000e1', false);
set role authenticated;
select zt.ok('invite: new person claims', public.claim_invite((select code from t_inv)));
select zt.ok('invite: only once', not public.claim_invite((select code from t_inv)));
reset role;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000d2', false);
set role authenticated;
select zt.ok('invite: counter', (public.my_invite()->>'invited')::int = 1);
select zt.ok('invite: cannot invite yourself', not public.claim_invite((select code from t_inv)));
reset role;

-- ---------- 042: защита от мошенников ----------
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-0000000000f1', 'trusted1@x.zm', '{"full_name":"Trusted One","role":"agent","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000f2', 'trusted2@x.zm', '{"full_name":"Trusted Two","role":"agent","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000f3', 'newbie@x.zm', '{"full_name":"Newbie","role":"owner","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-0000000000f4', 'tenant42@x.zm', '{"full_name":"Tenant","role":"seeker","terms_accepted":true}');
update profiles set created_at = now() - interval '90 days', phone = '+260 96 5550501', phone_verified_at = now(),
       licence_verified_at = now() where id = 'a0000000-0000-0000-0000-0000000000f1';
update profiles set created_at = now() - interval '90 days', phone = '+260 96 5550502', phone_verified_at = now(),
       licence_verified_at = now() where id = 'a0000000-0000-0000-0000-0000000000f2';
update profiles set phone = '+260 96 5550503', phone_verified_at = now() where id = 'a0000000-0000-0000-0000-0000000000f3';
-- оригинал проверенного агента
insert into properties(id,owner_id,title,description,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000f1','a0000000-0000-0000-0000-0000000000f1','Lovely 3 bed house in Roma',
  'Spacious 3 bedroom house with garden, borehole and solar, close to schools and shops.',
  'rent','house',10000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'agent');
select zt.ok('licensed agent with checked phone: published at once',
  (select status = 'active' from properties where id = 'b0000000-0000-0000-0000-0000000000f1'));
insert into property_images(property_id, url, sort_order) values ('b0000000-0000-0000-0000-0000000000f1', 'https://x/1.jpg', 0);
select public.photo_hashed((select id from property_images where property_id = 'b0000000-0000-0000-0000-0000000000f1'),
  repeat('1010', 16), 'aa', null);
-- тот же дом у другого проверенного агента, цена почти та же → группа, 0 баллов
insert into properties(id,owner_id,title,description,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000f2','a0000000-0000-0000-0000-0000000000f2','3 bedroom house Roma',
  'Nice family home with garden and borehole.', 'rent','house',10500,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'agent');
insert into property_images(property_id, url, sort_order) values ('b0000000-0000-0000-0000-0000000000f2', 'https://x/2.jpg', 0);
select public.photo_hashed((select id from property_images where property_id = 'b0000000-0000-0000-0000-0000000000f2'),
  repeat('1010', 15) || '1011', 'bb', null);
select zt.ok('same house by two verified agents: one group, no risk points',
  (select p1.dup_group is not null and p1.dup_group = p2.dup_group and coalesce(r.score, 0) = 0
     from properties p1, properties p2 left join listing_risk r on r.property_id = p2.id
    where p1.id = 'b0000000-0000-0000-0000-0000000000f1' and p2.id = 'b0000000-0000-0000-0000-0000000000f2'));
select zt.ok('group: exactly one card in search',
  (select count(*) = 1 from property_feed where id in ('b0000000-0000-0000-0000-0000000000f1','b0000000-0000-0000-0000-0000000000f2') and dup_lead));
select zt.ok('Also offered by shows the other agent',
  (select count(*) = 1 from public.also_offered('b0000000-0000-0000-0000-0000000000f1')));
-- тот же дом у нового аккаунта, цена ниже → риск
insert into properties(id,owner_id,title,description,deal_type,property_type,price,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000f3','a0000000-0000-0000-0000-0000000000f3','Cheap 3 bed house Roma',
  'Spacious 3 bedroom house with garden, borehole and solar, close to schools and shops.',
  'rent','house',6000,'SRID=4326;POINT(28.31 -15.41)','active',(select min(id) from areas),'owner');
insert into property_images(property_id, url, sort_order) values ('b0000000-0000-0000-0000-0000000000f3', 'https://x/3.jpg', 0);
select public.photo_hashed((select id from property_images where property_id = 'b0000000-0000-0000-0000-0000000000f3'),
  repeat('1010', 16), 'cc', null);
select zt.ok('copy by a new account with a lower price: risk points with a plain reason',
  (select score >= 35 and reasons::text like '%Photos match a listing by verified%'
     from listing_risk where property_id = 'b0000000-0000-0000-0000-0000000000f3'));
select zt.ok('new account listing waits for review', (select status = 'pending' from properties where id = 'b0000000-0000-0000-0000-0000000000f3'));
-- чат: просит предоплату
insert into conversations(id, property_id, buyer_id, seller_id) values
 ('c0000000-0000-0000-0000-0000000000f1', 'b0000000-0000-0000-0000-0000000000f1', 'a0000000-0000-0000-0000-0000000000f4', 'a0000000-0000-0000-0000-0000000000f1');
insert into messages(conversation_id, sender_id, body) values
 ('c0000000-0000-0000-0000-0000000000f1', 'a0000000-0000-0000-0000-0000000000f1', 'Please send the viewing fee by Airtel money first');
select zt.ok('chat: payment words are flagged', (select count(*) = 1 from chat_flags where kind = 'payment'
   and conversation_id = 'c0000000-0000-0000-0000-0000000000f1'));
select zt.ok('chat flag adds risk to the listing',
  (select reasons::text like '%asked for a deposit%' from listing_risk where property_id = 'b0000000-0000-0000-0000-0000000000f1'));
-- две жалобы «мошенничество» → на проверку, номер скрыт, письмо команде; 70+ → предупреждение в чате
insert into listing_reports(property_id, reporter_id, reason) values
 ('b0000000-0000-0000-0000-0000000000f1', 'a0000000-0000-0000-0000-0000000000f4', 'scam'),
 ('b0000000-0000-0000-0000-0000000000f1', 'a0000000-0000-0000-0000-0000000000f3', 'asked_prepayment');
select zt.ok('risk 40+: back to review automatically',
  (select status = 'pending' from properties where id = 'b0000000-0000-0000-0000-0000000000f1'));
select zt.ok('risk 70+: chats about this listing get a warning',
  (select risk_warned_at is not null from conversations where id = 'c0000000-0000-0000-0000-0000000000f1'));
select zt.ok('team alert queued and action logged',
  (select count(*) >= 1 from risk_alerts where property_id = 'b0000000-0000-0000-0000-0000000000f1')
  and (select count(*) >= 1 from admin_audit where action = 'risk_review' and target_id = 'b0000000-0000-0000-0000-0000000000f1'));
-- команда: «всё в порядке»
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
set role authenticated;
select zt.ok('Risk list for the team', jsonb_array_length(public.admin_risk_list(50)) >= 2);
select public.admin_risk_action('b0000000-0000-0000-0000-0000000000f1', 'safe', null);
reset role;
select zt.ok('marked safe: listing back in search, warning removed',
  (select p.status = 'active' and c.risk_warned_at is null from properties p, conversations c
    where p.id = 'b0000000-0000-0000-0000-0000000000f1' and c.id = 'c0000000-0000-0000-0000-0000000000f1'));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
set role authenticated;
select zt.err('only the Zumi owner can ban', 'OWNER_ONLY',
  $$select public.admin_risk_action('b0000000-0000-0000-0000-0000000000f3', 'ban', null)$$);
reset role;
select set_config('request.jwt.claim.sub', '', false);

-- ---------- 043: умная подстройка («For you») ----------
select set_config('request.jwt.claim.sub', '', false);
insert into properties(id,owner_id,title,description,deal_type,property_type,price,bedrooms,location,status,area_id,listed_by) values
 ('b0000000-0000-0000-0000-0000000000a1','a0000000-0000-0000-0000-0000000000f1','Sunny 2 bed flat near the mall',
  'Second floor flat with balcony and parking.', 'rent','apartment',12000,2,'SRID=4326;POINT(28.32 -15.40)','active',(select min(id) from areas),'agent'),
 ('b0000000-0000-0000-0000-0000000000a2','a0000000-0000-0000-0000-0000000000f1','Quiet two bedroom apartment',
  'Ground floor unit in a small gated block, water tank and backup power.', 'rent','apartment',13000,2,'SRID=4326;POINT(28.33 -15.40)','active',(select min(id) from areas),'agent'),
 ('b0000000-0000-0000-0000-0000000000a3','a0000000-0000-0000-0000-0000000000f1','Big family house with pool',
  'Four bedrooms, staff quarters, large yard.', 'rent','house',40000,4,'SRID=4326;POINT(28.36 -15.43)','active',(select max(id) from areas),'agent'),
 ('b0000000-0000-0000-0000-0000000000a4','a0000000-0000-0000-0000-0000000000f1','Plot for sale, title deeds',
  'Serviced plot ready to build.', 'sale','land',500000,null,'SRID=4326;POINT(28.37 -15.44)','active',(select max(id) from areas),'agent');
select public.track_interest('d0000000-0000-4000-8000-000000000001', 'view', 'b0000000-0000-0000-0000-0000000000a1', null);
select public.track_interest('d0000000-0000-4000-8000-000000000001', 'view', 'b0000000-0000-0000-0000-0000000000a1', null);
select public.track_interest('d0000000-0000-4000-8000-000000000001', 'save', 'b0000000-0000-0000-0000-0000000000a1', null);
select public.track_interest('d0000000-0000-4000-8000-000000000001', 'search', null,
  jsonb_build_object('deal','rent','type','apartment','area_id',(select min(id) from areas),'max_price',15000,'beds',2));
select public.track_interest('not-a-device', 'view', 'b0000000-0000-0000-0000-0000000000a1', null);
select zt.ok('043: guest actions are remembered by device (repeat view counted once)',
  (select count(*) = 3 from interest_events where device_id = 'd0000000-0000-4000-8000-000000000001'));
select zt.ok('043: junk device label is ignored',
  (select count(*) = 3 from interest_events where property_id = 'b0000000-0000-0000-0000-0000000000a1' or kind = 'search'));
select zt.ok('043: interest profile sees rent, flats and the area',
  (select (j->>'ready')::boolean and j->>'deal' = 'rent' and j->>'type' = 'apartment'
          and (j->'areas'->0->>'id')::int = (select min(id) from areas)
     from (select public.my_interests('d0000000-0000-4000-8000-000000000001') j) x));
select zt.ok('043: For you puts the similar flat first, with a plain reason',
  (select id = 'b0000000-0000-0000-0000-0000000000a2' and reason like 'In %'
     from public.recommend_for_me('d0000000-0000-4000-8000-000000000001', 5) limit 1));
select zt.ok('043: someone who only rents does not get plots for sale',
  (select count(*) = 0 from public.recommend_for_me('d0000000-0000-4000-8000-000000000001', 40)
    where id = 'b0000000-0000-0000-0000-0000000000a4'));
update properties set owner_id = null where id = 'b0000000-0000-0000-0000-0000000000a3';
select zt.ok('043: guests also get listings without an owner (demo)',
  (select count(*) = 1 from public.recommend_for_me('d0000000-0000-4000-8000-000000000001', 40)
    where id = 'b0000000-0000-0000-0000-0000000000a3'));
select zt.ok('043: a new device gets no For you block',
  (select count(*) = 0 from public.recommend_for_me('d0000000-0000-4000-8000-000000000009', 5)));
-- свои объявления не считаются интересом
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000f1', false);
select public.track_interest(null, 'view', 'b0000000-0000-0000-0000-0000000000a2', null);
select zt.ok('043: viewing your own listing is not an interest',
  (select count(*) = 0 from interest_events where user_id = 'a0000000-0000-0000-0000-0000000000f1'));
-- вход: история устройства переходит в аккаунт
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000f4', false);
select public.merge_device_interests('d0000000-0000-4000-8000-000000000001');
select zt.ok('043: after sign-in the device history belongs to the account',
  (select count(*) = 3 from interest_events where user_id = 'a0000000-0000-0000-0000-0000000000f4'));
select zt.ok('043: signed-in person gets For you on another device too',
  (select count(*) > 0 from public.recommend_for_me('d0000000-0000-4000-8000-000000000077', 5)));
-- выключатель для всего сайта
update app_settings set value = 'off' where key = 'personalize';
select public.track_interest(null, 'view', 'b0000000-0000-0000-0000-0000000000a2', null);
select zt.ok('043: site switch off — nothing recorded, no For you',
  (select count(*) = 3 from interest_events where user_id = 'a0000000-0000-0000-0000-0000000000f4')
  and (select count(*) = 0 from public.recommend_for_me(null, 5)));
update app_settings set value = 'on' where key = 'personalize';
-- человек выключает подстройку у себя: история стирается
select public.set_personalize(false);
select zt.ok('043: personal opt-out erases history and stops For you',
  (select count(*) = 0 from interest_events where user_id = 'a0000000-0000-0000-0000-0000000000f4')
  and (select count(*) = 0 from public.recommend_for_me(null, 5)));
select public.set_personalize(true);
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('043: app flags include personalize', (public.app_flags()->>'personalize')::boolean);

-- ---------- 044: команда готовит объявления, агент публикует ----------
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);  -- модератор команды
create temp table t44 as select public.admin_create_draft('a0000000-0000-0000-0000-0000000000f1',
  jsonb_build_object('title','Garden flat prepared by team','description','2 bed flat','deal_type','rent',
    'property_type','apartment','price','9,500','bedrooms',2,'area_id',(select min(id) from areas))) as id;
select zt.ok('044: team draft belongs to the agent, status prepared, team member recorded',
  (select owner_id = 'a0000000-0000-0000-0000-0000000000f1' and status = 'prepared'
          and prepared_by = 'a0000000-0000-0000-0000-000000000005' and price = 9500
     from properties where id = (select id from t44)));
select zt.ok('044: who created it is in the audit log',
  exists (select 1 from admin_audit where action = 'team_draft_created' and target_id = (select id::text from t44)
            and admin_id = 'a0000000-0000-0000-0000-000000000005'));
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('044: prepared listing is not public',
  not exists (select 1 from property_feed where id = (select id from t44)));
select zt.ok('044: prepared listing does not take a slot',
  (select used from public.listing_quota('a0000000-0000-0000-0000-0000000000f1'))
  = (select count(*)::int from properties where owner_id = 'a0000000-0000-0000-0000-0000000000f1'
       and status in ('active','draft','pending') and not is_demo));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000f3', false);
select zt.err('044: not a team member — cannot prepare listings', 'NOT_ADMIN',
  $q$select public.admin_create_draft('a0000000-0000-0000-0000-0000000000f1', '{"title":"x","deal_type":"rent","property_type":"house","price":1}')$q$);
select zt.err('044: someone else cannot publish the agent''s draft', 'NOT_PREPARED',
  format('select public.publish_prepared(%L)', (select id from t44)));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.err('044: only agents get team drafts', 'NOT_AN_AGENT',
  $q$select public.admin_create_draft('a0000000-0000-0000-0000-0000000000f4', '{"title":"x home","deal_type":"rent","property_type":"house","price":1}')$q$);
select zt.err('044: never into a team account', 'TEAM_ACCOUNT',
  $q$select public.admin_create_draft('a0000000-0000-0000-0000-000000000005', '{"title":"x home","deal_type":"rent","property_type":"house","price":1}')$q$);
select zt.ok('044: table import — good rows saved, bad rows explained',
  (select count(*) filter (where (r->>'ok')::boolean) = 1
          and count(*) filter (where r->>'error' like '%PRICE_REQUIRED%') = 1
          and count(*) filter (where r->>'error' like '%UNKNOWN_AREA%') = 1
     from jsonb_array_elements(public.admin_import_drafts('a0000000-0000-0000-0000-0000000000f1', jsonb_build_array(
       jsonb_build_object('title','Plot in Chalala','deal_type','sale','property_type','plot','price','350000'),
       jsonb_build_object('title','No price house','deal_type','rent','property_type','house','price',''),
       jsonb_build_object('title','Nowhere flat','deal_type','rent','property_type','flat','price','5000','area','Atlantis')))) r));
select public.admin_set_draft_images((select id from t44),
  '[{"url":"https://x.supabase.co/a.jpg","thumb_url":"https://x.supabase.co/a_t.jpg"},{"url":"https://x.supabase.co/b.jpg"}]');
select zt.ok('044: team adds photos to the draft', (select count(*) = 2 from property_images where property_id = (select id from t44)));
-- агент публикует сам
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000f1', false);
select zt.ok('044: agent publishes — trusted agent goes live at once', public.publish_prepared((select id from t44)) = 'active');
select zt.ok('044: published listing is active and approved',
  (select status = 'active' and approved_at is not null from properties where id = (select id from t44)));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.err('044: team cannot touch a published listing', 'NOT_PREPARED',
  format($q$select public.admin_set_draft_images(%L, '[]')$q$, (select id from t44)));
-- лимит проверяется при публикации
select public.admin_create_draft('a0000000-0000-0000-0000-0000000000f2',
  '{"title":"Over the limit flat","deal_type":"rent","property_type":"apartment","price":"7000"}');
update profiles set extra_listing_slots = -1000 where id = 'a0000000-0000-0000-0000-0000000000f2';
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-0000000000f2', false);
select zt.err('044: limit is checked when the agent publishes', 'LISTING_LIMIT_REACHED',
  format('select public.publish_prepared(%L)',
         (select id from properties where title = 'Over the limit flat')));
update profiles set extra_listing_slots = 0 where id = 'a0000000-0000-0000-0000-0000000000f2';
select zt.ok('044: email to the agent is wired in', position('team_drafts' in pg_get_functiondef('public.email_due(int)'::regprocedure)) > 0);

-- ---------- 045: «забрать профиль» ----------
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
create temp table t45 as select public.admin_create_invite('Grace Phiri', 'Phiri Homes', '0977 000 111') as j;
select zt.ok('045: only the hash of the link is stored',
  (select token_hash = public._invite_hash((select j->>'token' from t45)) and phone = '+260977000111'
     from agent_invites where id = ((select j->>'id' from t45))::uuid));
select public.admin_create_invite_draft(((select j->>'id' from t45))::uuid,
  '{"title":"Prepared 3 bed house","deal_type":"rent","property_type":"house","price":"12000","bedrooms":3}');
select zt.err('045: phone that already has an account — use the agent''s account instead', 'PHONE_HAS_ACCOUNT',
  $q$select public.admin_create_invite('Someone', null, '+260 96 5550501')$q$);
select zt.err('045: one open invite per phone', 'INVITE_EXISTS',
  $q$select public.admin_create_invite('Grace again', null, '+260977000111')$q$);
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('045: drafts of an unclaimed profile are not public',
  not exists (select 1 from property_feed where title = 'Prepared 3 bed house'));
select zt.ok('045: the link shows name, masked phone and number of drafts',
  (select (j->>'ok')::boolean and (j->>'drafts')::int = 1 and j->>'phone_hint' not like '%000111%'
     from (select public.claim_profile_info((select j->>'token' from t45)) j) x));
select zt.ok('045: a wrong link says not found', (public.claim_profile_info('nope')->>'reason') = 'not_found');
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-00000000c451', 'grace45@x.zm', '{"full_name":"","role":"owner","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-00000000c452', 'other45@x.zm', '{"full_name":"Other","role":"owner","terms_accepted":true}');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c451', false);
select zt.err('045: phone must be confirmed with a code first', 'PHONE_REQUIRED',
  format('select public.claim_profile(%L)', (select j->>'token' from t45)));
update profiles set phone = '+260 96 5550745', phone_verified_at = now() where id = 'a0000000-0000-0000-0000-00000000c452';
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c452', false);
select zt.err('045: a different confirmed phone cannot take the profile', 'PHONE_MISMATCH',
  format('select public.claim_profile(%L)', (select j->>'token' from t45)));
update profiles set phone = '+260977000111', phone_verified_at = now() where id = 'a0000000-0000-0000-0000-00000000c451';
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c451', false);
select zt.ok('045: matching phone takes the profile', public.claim_profile((select j->>'token' from t45)) = 1);
select zt.ok('045: profile details and drafts now belong to the agent',
  (select role = 'agent' and full_name = 'Grace Phiri' and agency_name = 'Phiri Homes'
         from profiles where id = 'a0000000-0000-0000-0000-00000000c451')
  and (select owner_id = 'a0000000-0000-0000-0000-00000000c451' and status = 'prepared'
         from properties where title = 'Prepared 3 bed house'));
select zt.err('045: the link works only once', 'INVITE_NOT_FOUND',
  format('select public.claim_profile(%L)', (select j->>'token' from t45)));
-- просроченная ссылка и уборка через 30 дней
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
create temp table t45b as select public.admin_create_invite('Old Invite', null, '0977 000 222') as j;
select public.admin_create_invite_draft(((select j->>'id' from t45b))::uuid,
  '{"title":"Forgotten draft","deal_type":"sale","property_type":"land","price":"100000"}');
update agent_invites set expires_at = now() - interval '1 day' where id = ((select j->>'id' from t45b))::uuid;
select zt.ok('045: expired link says expired', (public.claim_profile_info((select j->>'token' from t45b))->>'reason') = 'expired');
update agent_invites set created_at = now() - interval '31 days' where id = ((select j->>'id' from t45b))::uuid;
select public.cleanup_agent_invites();
select zt.ok('045: after 30 days unused invite and its drafts are deleted',
  not exists (select 1 from properties where title = 'Forgotten draft')
  and not exists (select 1 from agent_invites where id = ((select j->>'id' from t45b))::uuid)
  and exists (select 1 from properties where title = 'Prepared 3 bed house'));
select set_config('request.jwt.claim.sub', '', false);


-- ---------- 046: сразу в поиск, команда смотрит после ----------
reset role;
update app_settings set value = 'false' where key = 'premoderation';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c452', false);
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id)
values ('b0000000-0000-0000-0000-000000000461', auth.uid(),'Instant flat','rent','apartment',6000,
        'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas));
select zt.ok('046: listing of a brand-new account goes live at once',
  (select status = 'active' and approved_at is not null from properties where id = 'b0000000-0000-0000-0000-000000000461'));
select set_config('request.jwt.claim.sub', '', false);
select zt.ok('046: and is visible in search', exists (select 1 from property_feed where id = 'b0000000-0000-0000-0000-000000000461'));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c451', false);
select zt.ok('046: prepared listing goes live right after Publish',
  public.publish_prepared((select id from properties where title = 'Prepared 3 bed house')) = 'active');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000005', false);
select zt.ok('046: the team sees new listings to look at',
  'b0000000-0000-0000-0000-000000000461'::uuid in (select public.admin_new_listings(14)));
select zt.ok('046: safety check only flags suspicious listings for the team (does not hide them)',
  position('risk_flag' in pg_get_functiondef('public.risk_recalc(uuid)'::regprocedure)) > 0);
select zt.ok('046: admin counter includes new unchecked listings', (public.admin_stats()->>'listings_new')::int >= 2);
select public.admin_check_listing('b0000000-0000-0000-0000-000000000461');
select zt.ok('046: "Looks OK" removes it from the list',
  'b0000000-0000-0000-0000-000000000461'::uuid not in (select public.admin_new_listings(14)));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c452', false);
select zt.ok('046: people outside the team get an empty list', not exists (select public.admin_new_listings(14)));
select zt.err('046: only the team marks listings as checked', 'NOT_ADMIN',
  $q$select public.admin_check_listing('b0000000-0000-0000-0000-000000000461')$q$);
reset role;
update app_settings set value = 'true' where key = 'premoderation';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c452', false);
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id)
values ('b0000000-0000-0000-0000-000000000462', auth.uid(),'Waiting flat','rent','apartment',6100,
        'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas));
select zt.ok('046: switch back on — new accounts wait for review again',
  (select status = 'pending' from properties where id = 'b0000000-0000-0000-0000-000000000462'));
reset role;
select set_config('request.jwt.claim.sub', '', false);


-- ---------- 047: нажатия на важные кнопки ----------
reset role;
select zt.ok('047: taps on the agent page are counted',
  (select sum(n) = 1 from click_stats where kind = 'web_agent_wa' and target = 'a0000000-0000-0000-0000-0000000000d1')
  and (select sum(n) = 30 from click_stats where kind = 'web_agent_call' and target = 'a0000000-0000-0000-0000-0000000000d1'));
set role anon;
select public.track_click('app_post_start', null, 'dev-1');
select public.track_click('app_post_start', null, 'dev-1');
select public.track_click('app_post_start', null, 'dev-2');
select public.track_click('not_a_button', null, 'dev-2');
reset role;
select zt.ok('047: app taps counted — clicks and different people',
  (select n = 3 and people = 2 from click_stats where kind = 'app_post_start' and day = current_date));
select zt.ok('047: unknown buttons are ignored', not exists (select 1 from click_stats where kind = 'not_a_button'));
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
select zt.ok('047: the team sees the report',
  (select clicks = 3 from public.click_report(30) where button = 'App · Post a listing (opened)'));
select zt.ok('047: report is only for the team (or the SQL Editor)',
  position('is_admin()' in pg_get_functiondef('public.click_report(int)'::regprocedure)) > 0
  and not has_function_privilege('anon', 'public.click_report(int)', 'execute'));
select set_config('request.jwt.claim.sub', '', false);


-- ---------- 048: подтверждение по SMS (человек сам отправляет SMS) ----------
reset role;
update app_settings set value = '260970000999' where key = 'sms_verify_number';
insert into auth.users(id, email, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-00000000c481', 'sms48@x.zm', '{"full_name":"Sms User","role":"agent","terms_accepted":true}');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
create temp table t48b as select public.admin_create_invite('Sms Agent', null, '0965550481') as j;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select zt.ok('048: the app knows the Zumi SMS number', public.app_flags()->>'sms_verify' = '260970000999');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c481', false);
create temp table t48 as select public.start_phone_code() as j;
grant select on t48 to authenticated;
select zt.ok('048: one code for WhatsApp and SMS', (select length(j->>'code') = 6 and j->>'sms_number' = '260970000999' from t48));
reset role;
select zt.ok('048: wrong code is refused', public.confirm_sms_code('Zumi code 000000', '0965550481') in ('expired', 'unknown'));
select zt.ok('048: SMS from the person confirms the number it was sent from',
  public.confirm_sms_code('Zumi code ' || (select j->>'code' from t48), '0965550481') = 'ok');
select zt.ok('048: number saved in international format, confirmed via incoming SMS',
  (select phone = '+260965550481' and phone_verified_at is not null and phone_verify_channel = 'sms_in'
     from profiles where id = 'a0000000-0000-0000-0000-00000000c481'));
select zt.ok('048: a code works only once', public.confirm_sms_code('Zumi code ' || (select j->>'code' from t48), '0965550481') = 'expired');
select zt.ok('048: only the server function may confirm', not has_function_privilege('anon', 'public.confirm_sms_code(text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.confirm_sms_code(text,text)', 'execute'));
-- «забрать профиль» — только с номером, подтверждённым через WhatsApp
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c481', false);
select zt.err('048: a number confirmed by incoming SMS cannot take a profile', 'PHONE_VIA_WHATSAPP',
  format('select public.claim_profile(%L)', (select j->>'token' from t48b)));
update app_settings set value = '' where key = 'sms_verify_number';
select set_config('request.jwt.claim.sub', '', false);


-- ---------- 049: номера — 3 в день с почтой, 15 с телефоном ----------
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, email_confirmed_at, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-00000000c491', 'seek49@x.zm', now(), '{"full_name":"Seeker 49","role":"owner","terms_accepted":true}'),
 ('a0000000-0000-0000-0000-00000000c492', 'nomail49@x.zm', null, '{"full_name":"No Mail","role":"owner","terms_accepted":true}');
update app_settings set value = 'false' where key = 'premoderation';
insert into properties(id,owner_id,title,deal_type,property_type,price,location,status,area_id,contact_phone)
select ('b0000000-0000-0000-0000-00000000049' || g)::uuid, 'a0000000-0000-0000-0000-000000000002', 'Number test ' || g,
       'rent','house',5000 + g,'SRID=4326;POINT(28.3 -15.4)','active',(select min(id) from areas), '+26097111000' || g
  from generate_series(1, 4) g;
update app_settings set value = 'true' where key = 'premoderation';
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c491', false);
select zt.ok('049: with a confirmed email you see numbers without confirming the phone',
  public.reveal_phone('b0000000-0000-0000-0000-000000000491') = '+260971110001');
select public.reveal_phone('b0000000-0000-0000-0000-000000000492');
select public.reveal_phone('b0000000-0000-0000-0000-000000000493');
select zt.ok('049: the same number again does not count twice', public.reveal_phone('b0000000-0000-0000-0000-000000000491') = '+260971110001');
select zt.err('049: the 4th number a day asks to confirm the phone', 'PHONE_FOR_MORE',
  $q$select public.reveal_phone('b0000000-0000-0000-0000-000000000494')$q$);
reset role;
update profiles set phone = '+260965550491', phone_verified_at = now(), phone_verify_channel = 'whatsapp'
 where id = 'a0000000-0000-0000-0000-00000000c491';
set role authenticated;
select zt.ok('049: after confirming the phone — more numbers (up to 15)', public.reveal_phone('b0000000-0000-0000-0000-000000000494') = '+260971110004');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c492', false);
select zt.err('049: email not confirmed — no numbers', 'PHONE_NOT_VERIFIED',
  $q$select public.reveal_phone('b0000000-0000-0000-0000-000000000491')$q$);
reset role;
select set_config('request.jwt.claim.sub', '', false);


-- ---------- 050: понятные ответы + вход по номеру ----------
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(id, email, email_confirmed_at, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-00000000c501', 'v50@x.zm', now(), '{"full_name":"V Fifty","role":"owner","terms_accepted":true}');
set role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000c501', false);
create temp table t50 as select public.start_phone_code('sms') as j;
grant select on t50 to authenticated;
select zt.ok('050: while waiting the screen sees "waiting"', public.phone_code_status((select j->>'code' from t50)) = 'waiting');
reset role;
select zt.ok('050: number of another account → "taken"',
  public.confirm_sms_code('Zumi code ' || (select j->>'code' from t50), '0965550481') = 'taken');
set role authenticated;
select zt.ok('050: and the screen is told so (no endless waiting)', public.phone_code_status((select j->>'code' from t50)) = 'taken');
select zt.ok('050: someone else cannot read my code status', public.phone_code_status('000000') = 'expired');
reset role;
-- вход без пароля по WhatsApp: номер +260971110000 подтверждён у пользователя …031
set role anon;
create temp table t50l as select public.start_phone_login('whatsapp') as j;
select zt.ok('050: sign-in code and secret are given', (select length(j->>'code') = 6 and length(j->>'secret') >= 32 from t50l));
select zt.ok('050: without the secret nobody sees the result', public.phone_login_status((select j->>'code' from t50l), 'wrong') = 'expired');
reset role;
select zt.ok('050: WhatsApp message from a confirmed number signs in',
  public.confirm_whatsapp_code('Zumi sign-in code ' || (select j->>'code' from t50l), '260971110000') = 'login_ok');
set role anon;
select zt.ok('050: the browser with the secret sees "ok"',
  public.phone_login_status((select j->>'code' from t50l), (select j->>'secret' from t50l)) = 'ok');
select zt.err('050: only the server function hands out the session', 'permission denied',
  format('select public.phone_login_take(%L, %L)', (select j->>'code' from t50l), (select j->>'secret' from t50l)));
reset role;
select zt.ok('050: the server function gets the account email once',
  public.phone_login_take((select j->>'code' from t50l), (select j->>'secret' from t50l)) = 'wa@x.zm');
select zt.ok('050: and only once', public.phone_login_take((select j->>'code' from t50l), (select j->>'secret' from t50l)) is null);
set role anon;
create temp table t50m as select public.start_phone_login('whatsapp') as j;
reset role;
select zt.ok('050: unknown number → "no account"',
  public.confirm_whatsapp_code('Zumi sign-in code ' || (select j->>'code' from t50m), '260977777777') = 'no_account');
create temp table t50s as select public.start_phone_login('sms') as j;
select zt.ok('050: sign-in by SMS is off by default (sender can be faked)',
  public.confirm_sms_code('Zumi sign-in code ' || (select j->>'code' from t50s), '0971110000') = 'sms_off');
select zt.ok('050: the app knows whether the test code is on', (public.app_flags()->>'otp_test') is not null);
select zt.ok('050: team gets an email when the SMS phone is silent',
  position('sms_silent' in pg_get_functiondef('public.email_due(int)'::regprocedure)) > 0);
select set_config('request.jwt.claim.sub', '', false);


-- ---------- 051: «забрать профиль» через WhatsApp, почта потом ----------
reset role;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', false);
create temp table t51i as select public.admin_create_invite('Claim Agent', 'Claim Homes', '+260977000511') as j;
create temp table t51x as select public.admin_create_invite('Other Agent', null, '+260977000512') as j;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
create temp table t51c as select public.start_phone_login('whatsapp', 'claim') as j;
create temp table t51d as select public.start_phone_login('whatsapp', 'claim') as j;
reset role;
select zt.ok('051: WhatsApp from the invite number is accepted for taking the profile',
  public.confirm_whatsapp_code('Zumi code ' || (select j->>'code' from t51c), '260977000511') = 'claim_ok');
select zt.ok('051: the browser sees the number confirmed',
  public.phone_login_status((select j->>'code' from t51c), (select j->>'secret' from t51c)) = 'phone_ok');
select zt.ok('051: check passes for the right invite and number',
  (public.claim_signup_check((select j->>'token' from t51i), (select j->>'code' from t51c), (select j->>'secret' from t51c))->>'phone') = '+260977000511');
select public.confirm_whatsapp_code('Zumi code ' || (select j->>'code' from t51d), '260977000999');
select zt.err('051: another number cannot take this profile', 'PHONE_MISMATCH',
  format('select public.claim_signup_check(%L, %L, %L)', (select j->>'token' from t51i), (select j->>'code' from t51d), (select j->>'secret' from t51d)));
select zt.ok('051: only the server function may check and take',
  not has_function_privilege('anon', 'public.claim_signup_check(text,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.claim_profile_as(uuid,text,text,text,boolean)', 'execute'));
-- функция claim-signup создаёт аккаунт с почтой (без письма) и забирает профиль
insert into auth.users(id, email, email_confirmed_at, raw_user_meta_data) values
 ('a0000000-0000-0000-0000-00000000c511', 'claim51@x.zm', now(), '{"full_name":"Claim Agent","role":"agent","terms_accepted":true}');
select zt.ok('051: profile taken in one go',
  public.claim_profile_as('a0000000-0000-0000-0000-00000000c511', (select j->>'token' from t51i), '+260977000511',
                          (select j->>'code' from t51c), true) >= 0);
select zt.ok('051: number confirmed via WhatsApp, email to confirm later',
  (select phone_verified_at is not null and phone_verify_channel = 'whatsapp' and role = 'agent' and email_check_pending
     from profiles where id = 'a0000000-0000-0000-0000-00000000c511'));
select zt.ok('051: the invite is used up', (select claimed_at is not null and token_hash is null from agent_invites
  where claimed_by = 'a0000000-0000-0000-0000-00000000c511'));
select zt.err('051: the same link cannot be used again', 'INVITE_NOT_FOUND',
  format('select public.claim_signup_check(%L, %L, %L)', (select j->>'token' from t51i), (select j->>'code' from t51c), (select j->>'secret' from t51c)));
-- почта: письмо от Zumi → ссылка → «Email confirmed»
create temp table t51e as select public.email_check_new('a0000000-0000-0000-0000-00000000c511') as j;
grant select on t51e to anon;
set role anon;
select zt.ok('051: wrong link does not confirm', public.confirm_email_check('nope') = 'invalid');
select zt.ok('051: the link from the email confirms it', public.confirm_email_check((select j->>'token' from t51e)) = 'ok');
reset role;
select zt.ok('051: email confirmed — alerts can go out now',
  (select not email_check_pending and email_checked_at is not null from profiles where id = 'a0000000-0000-0000-0000-00000000c511'));
select zt.ok('051: unconfirmed emails get no alerts',
  position('email_check_pending' in pg_get_functiondef('public.email_due(int)'::regprocedure)) > 0);

-- ---------- 052: регистрация без ожидания письма + через WhatsApp ----------
reset role;
insert into auth.users(id, email, email_confirmed_at, raw_user_meta_data, raw_app_meta_data) values
 ('a0000000-0000-0000-0000-00000000c521', 'new52@x.zm', now(), '{"full_name":"New Seeker","role":"seeker","terms_accepted":true}', '{"provider":"email"}'),
 ('a0000000-0000-0000-0000-00000000c522', 'google52@x.zm', now(), '{"full_name":"G User"}', '{"provider":"google"}');
select zt.ok('052: email sign-up — signed in, email to confirm later',
  (select email_check_pending from profiles where id = 'a0000000-0000-0000-0000-00000000c521'));
select zt.ok('052: Google sign-up — email already confirmed by Google',
  (select not email_check_pending from profiles where id = 'a0000000-0000-0000-0000-00000000c522'));
select zt.ok('052: unconfirmed email — no free numbers yet',
  public._reveal_allowance('a0000000-0000-0000-0000-00000000c521') = 0);
update auth.users set email_confirmed_at = null where id = 'a0000000-0000-0000-0000-00000000c521';
update auth.users set email_confirmed_at = now() where id = 'a0000000-0000-0000-0000-00000000c521';
select zt.ok('052: link from the Supabase email also confirms it',
  (select not email_check_pending from profiles where id = 'a0000000-0000-0000-0000-00000000c521')
  and public._reveal_allowance('a0000000-0000-0000-0000-00000000c521') = 3);
-- через WhatsApp: новый номер
set role anon;
create temp table t52s as select public.start_phone_login('whatsapp', 'signup') as j;
create temp table t52t as select public.start_phone_login('whatsapp', 'signup') as j;
reset role;
select zt.ok('052: sign-up code has no SMS option', (select j->>'sms_number' from t52s) is null);
select zt.ok('052: WhatsApp message accepted for sign-up',
  public.confirm_whatsapp_code('Zumi code ' || (select j->>'code' from t52s), '260977000521') = 'claim_ok');
select zt.ok('052: browser sees the number confirmed',
  public.phone_login_status((select j->>'code' from t52s), (select j->>'secret' from t52s)) = 'phone_ok');
select zt.ok('052: check returns the number, no existing account',
  (select (j->>'phone') = '+260977000521' and (j->>'user_id') is null
     from (select public.phone_signup_check((select j->>'code' from t52s), (select j->>'secret' from t52s)) as j) x));
select zt.err('052: wrong secret does not pass', 'CODE_EXPIRED',
  format('select public.phone_signup_check(%L, %L)', (select j->>'code' from t52s), 'x'));
insert into auth.users(id, email, email_confirmed_at, raw_user_meta_data, raw_app_meta_data) values
 ('a0000000-0000-0000-0000-00000000c523', 'wa52@x.zm', now(), '{"full_name":"WA Agent","role":"agent","terms_accepted":true}', '{"provider":"email"}');
select public.phone_signup_finish('a0000000-0000-0000-0000-00000000c523', '+260977000521', (select j->>'code' from t52s));
select zt.ok('052: WhatsApp sign-up — number confirmed at once, email later',
  (select phone_verified_at is not null and phone_verify_channel = 'whatsapp' and role = 'agent' and email_check_pending
     from profiles where id = 'a0000000-0000-0000-0000-00000000c523'));
select zt.err('052: the code works only once', 'CODE_EXPIRED',
  format('select public.phone_signup_check(%L, %L)', (select j->>'code' from t52s), (select j->>'secret' from t52s)));
-- тот же номер ещё раз → это вход в существующий аккаунт
select public.confirm_whatsapp_code('Zumi code ' || (select j->>'code' from t52t), '260977000521');
select zt.ok('052: number that already has an account — server sees that account',
  (public.phone_signup_check((select j->>'code' from t52t), (select j->>'secret' from t52t))->>'user_id')
    = 'a0000000-0000-0000-0000-00000000c523');
select zt.ok('052: only the server function may create accounts',
  not has_function_privilege('anon', 'public.phone_signup_check(text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.phone_signup_finish(uuid,text,text)', 'execute'));
-- шаги регистрации считаются
set role anon;
select public.track_click('app_signup_open', null, 'dev52');
select public.track_click('app_signup_done', null, 'dev52');
reset role;
select zt.ok('052: sign-up steps are counted',
  (select count(*) from signup_report() where step like 'Sign-up%') >= 2);

-- ---------- 053: чужая история интересов закрыта, своя подстройка работает ----------
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select public.track_interest('d0000000-0000-4000-8000-000000000050', 'view', 'b0000000-0000-0000-0000-0000000000a1', null);
select zt.ok('053: guest still gets own interests (personalization works)',
  (select public.my_interests('d0000000-0000-4000-8000-000000000050') is not null));
select zt.ok('053: guest still gets For you (no error)',
  (select count(*) >= 0 from public.recommend_for_me('d0000000-0000-4000-8000-000000000050', 5)));
select zt.err('053: guest cannot read someone else''s interest profile', 'permission denied',
  'select public._interest_profile(''a0000000-0000-0000-0000-0000000000f1'', null)');
select zt.err('053: guest cannot read someone else''s interest rows', 'permission denied',
  'select * from public._interest_rows(''a0000000-0000-0000-0000-0000000000f1'', null)');
reset role;
set role authenticated;
select zt.err('053: signed-in user cannot read someone else''s interest profile', 'permission denied',
  'select public._interest_profile(''a0000000-0000-0000-0000-0000000000f1'', null)');
reset role;

select zt.ok('ALL CHECKS PASSED', true);
