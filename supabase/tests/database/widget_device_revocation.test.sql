begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as partner,
       gen_random_uuid() as owner_cg, gen_random_uuid() as partner_cg,
       gen_random_uuid() as log, gen_random_uuid() as phone,
       gen_random_uuid() as partner_phone, gen_random_uuid() as replacement,
       gen_random_uuid() as timer, gen_random_uuid() as job \gset
insert into auth.users(id) values (:'owner'), (:'partner');
insert into logs(id, owner_id, practice) values (:'log', :'owner', true);
insert into members(log_id, user_id, caregiver_id, display_name, role, status) values
  (:'log', :'owner', :'owner_cg', 'Owner', 'owner', 'active'),
  (:'log', :'partner', :'partner_cg', 'Partner', 'member', 'active');
insert into devices(id, log_id, user_id, widget_key_hash) values
  (:'partner_phone', :'log', :'partner', sha256('partner-key'::bytea));
insert into summary(log_id, last_feed_at_ms, hlc_w, hlc_c) values (:'log', 42, 100, 1);

select ok(not has_function_privilege('anon', 'revoke_widget_device(uuid,bytea)', 'execute')
          and not has_function_privilege('authenticated', 'revoke_widget_device(uuid,bytea)', 'execute')
          and has_function_privilege('service_role', 'revoke_widget_device(uuid,bytea)', 'execute'),
          'only service role can call revocation');

select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims \gset
set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select throws_ok(
  format('select revoke_widget_device(%L, sha256(%L::bytea))', :'phone', 'owner-key'),
  '42501', null, 'authenticated caller cannot call revocation');
select throws_ok(
  format('select register_push_device_with_widget_key(%L,%L,%L,%L,sha256(%L::bytea))',
    :'phone', :'log', 'ab', :'owner_cg', 'partner-key'),
  '23505', null, 'reused key fails atomic registration');
select ok(not exists(select from devices where id = :'phone'), 'failed key registration leaves no device');
select register_push_device_with_widget_key(:'phone', :'log', 'ab', :'owner_cg', sha256('owner-key'::bytea));
select register_push_device_with_widget_key(:'phone', :'log', null, :'owner_cg', sha256('owner-key'::bytea));
select is((select apns_token from devices where id = :'phone'), 'ab', 'atomic retry preserves push token');
select throws_ok(
  format('select update_timer_token(%L,%L,%L,%L,%L)', :'partner_phone', :'log', :'owner_cg', 'bc', :'timer'),
  '42501', null, 'timer RPC cannot update a partner device');
select update_timer_token(:'phone', :'log', :'owner_cg', 'bc');
select update_timer_token(:'phone', :'log', :'owner_cg', 'cd', :'timer');
select is((select pts_token from devices where id = :'phone'), 'bc', 'session update preserves start token');
select is((select token from activity_tokens where device_id = :'phone' and session_id = :'timer'),
  'cd', 'session token is registered for an existing device');
reset role;

insert into activity_tokens(device_id, session_id, token) values (:'partner_phone', :'timer', 'de');
insert into push_jobs(event_id, log_id) values (:'job', :'log');
insert into push_deliveries(event_id, device_id, kind) values
  (:'job', :'phone', 'background'), (:'job', :'partner_phone', 'background');

set local role service_role;
select is((select last_feed_at_ms from read_widget_summary(sha256('owner-key'::bytea))),
  42::bigint, 'committed registration makes the digest revocable even without a client reply');
select is(revoke_widget_device(:'phone', sha256('incorrect'::bytea)), false, 'wrong key cannot delete');
select is(revoke_widget_device(:'partner_phone', sha256('owner-key'::bytea)), false,
  'known key cannot delete a different device');
select is(revoke_widget_device(:'phone', sha256('owner-key'::bytea)), true, 'matching pair deletes its device');
select is_empty($$select * from read_widget_summary(sha256('owner-key'::bytea))$$, 'deleted key cannot read');
select is(revoke_widget_device(:'phone', sha256('owner-key'::bytea)), false, 'repeat reports no match');
select ok(not exists(select from devices where id = :'phone')
          and not exists(select from activity_tokens where device_id = :'phone')
          and not exists(select from push_deliveries where device_id = :'phone'),
          'only the device and its existing cascade rows disappear');
select ok(exists(select from devices where id = :'partner_phone')
          and exists(select from activity_tokens where device_id = :'partner_phone')
          and exists(select from push_deliveries where device_id = :'partner_phone')
          and exists(select from push_jobs where event_id = :'job')
          and exists(select from logs where id = :'log')
          and (select count(*) from members where log_id = :'log') = 2
          and (select last_feed_at_ms from summary where log_id = :'log') = 42,
          'partner rows and shared log data are intact');
reset role;

set local role authenticated;
select throws_ok(
  format('select update_timer_token(%L,%L,%L,%L)', :'phone', :'log', :'owner_cg', 'de'),
  '42501', null, 'late start token cannot recreate a revoked device');
select throws_ok(
  format('select update_timer_token(%L,%L,%L,%L,%L)', :'phone', :'log', :'owner_cg', 'de', :'timer'),
  '42501', null, 'late session token cannot recreate a revoked device');
select ok(not exists(select from devices where id = :'phone'), 'revoked device stays gone');
select register_push_device_with_widget_key(
  :'replacement', :'log', null, :'owner_cg', sha256('owner-key'::bytea));
reset role;
set local role service_role;
select is(revoke_widget_device(:'phone', sha256('owner-key'::bytea)), false,
  'old revocation cannot delete a new enrollment even with a reused key');
select ok(exists(select from devices where id = :'replacement'), 'new enrollment survives');
reset role;

select * from finish();
rollback;
