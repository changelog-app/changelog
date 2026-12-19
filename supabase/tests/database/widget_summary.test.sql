begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as account, gen_random_uuid() as other,
       gen_random_uuid() as first_caregiver,
       gen_random_uuid() as first_log, gen_random_uuid() as second_log,
       gen_random_uuid() as first_phone, gen_random_uuid() as second_phone \gset
insert into auth.users(id) values (:'account'), (:'other');
insert into logs(id, owner_id, practice, created_at) values
  (:'first_log', :'account', true, to_timestamp(1)), (:'second_log', :'other', true, to_timestamp(2));
insert into members(log_id, user_id, caregiver_id, display_name, role, status) values
  (:'first_log', :'account', :'first_caregiver', 'First', 'owner', 'active'),
  (:'second_log', :'other', gen_random_uuid(), 'Second', 'owner', 'active');
insert into devices(id, log_id, user_id) values
  (:'second_phone', :'second_log', :'other');
select json_build_object('sub', :'account', 'role', 'authenticated')::text as first_claims,
       json_build_object('sub', :'other', 'role', 'authenticated')::text as second_claims \gset

select ok(not has_function_privilege('anon', 'read_widget_summary(bytea)', 'execute')
          and not has_function_privilege('authenticated', 'read_widget_summary(bytea)', 'execute'),
          'only the service can resolve a widget digest');
set local role authenticated;
set local request.jwt.claims to :'first_claims';
select register_push_device(:'first_phone', :'first_log', null, :'first_caregiver');
select ok(exists(select from devices where id = :'first_phone' and apns_token is null),
          'widget can enroll before the background token arrives');
select register_push_device(:'first_phone', :'first_log', 'ab', :'first_caregiver');
select register_push_device(:'first_phone', :'first_log', null, :'first_caregiver');
select is((select apns_token from devices where id = :'first_phone'), 'ab',
          'widget enrollment retry preserves background push token');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'first_phone', :'first_log', '', :'first_caregiver'),
                 '22023', null, 'empty string is not a token');
select throws_ok(format('select register_widget_key(%L, %L::bytea)', :'first_phone', 'short'),
                 '22023', null, 'registration requires a 32-byte digest');
select register_widget_key(:'first_phone', sha256('first'::bytea));
select put_summary(:'first_log', '{"last_feed_at_ms":42,"nursing_since_ms":43}', 100, 1);
set local request.jwt.claims to :'second_claims';
select register_widget_key(:'second_phone', sha256('second'::bytea));
reset role;
update summary set updated_at = timestamptz '1970-01-01 00:01:05.987654+00', nursing_by = gen_random_uuid()
  where log_id = :'first_log';

set local role service_role;
select is((select to_jsonb(s) from read_widget_summary(sha256('first'::bytea)) s),
  '{"last_feed_at_ms":42,"last_diaper_at_ms":null,"nursing_since_ms":43,"updated_at_ms":65987}'::jsonb,
  'only four times from the bound log; updated time in whole milliseconds');
select is((select to_jsonb(s) from read_widget_summary(sha256('second'::bytea)) s),
  '{"last_feed_at_ms":null,"last_diaper_at_ms":null,"nursing_since_ms":null,"updated_at_ms":2000}'::jsonb,
  'another active device with no summary sees an empty log, not the first log');
select is_empty($q$select * from read_widget_summary(sha256('unknown'::bytea))$q$, 'unknown key');
reset role;

update logs set practice = false where id = :'first_log';
select is_empty($q$select * from read_widget_summary(sha256('first'::bytea))$q$, 'no real log in the practice trial');
update logs set practice = true where id = :'first_log';
update members set status = 'pending' where log_id = :'first_log';
select is_empty($q$select * from read_widget_summary(sha256('first'::bytea))$q$,
                'inactive membership denies an otherwise matching device and log');
set local role authenticated;
set local request.jwt.claims to :'first_claims';
select throws_ok(format('select register_widget_key(%L, sha256(%L::bytea))', :'first_phone', 'new'),
                 '42501', null, 'inactive member cannot rotate key on an existing device');
reset role;
delete from devices where id = :'second_phone';
select is_empty($q$select * from read_widget_summary(sha256('second'::bytea))$q$, 'device deletion revokes key');

select * from finish();
rollback;
