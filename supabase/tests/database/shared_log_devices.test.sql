begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

\set owner  '00000000-0000-4000-8000-000000000001'
\set guest  '00000000-0000-4000-8000-000000000002'
\set phone  '30000000-0000-4000-8000-000000000001'
\set spare  '30000000-0000-4000-8000-000000000002'
\set session '40000000-0000-4000-8000-000000000001'
insert into auth.users(id) values (:'owner'), (:'guest');
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims \gset

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', gen_random_uuid(), false) as log \gset
select create_invite(:'log', false)->>'code' as code \gset
set local request.jwt.claims to :'guest_claims';
select format('insert into devices(id,log_id,user_id) values (%L,%L,%L)', :'phone', :'log', :'guest') as add_phone \gset
select throws_ok(:'add_phone', '42501', null, 'stranger cannot register device in log');
select throws_ok(format('select accept_invite(%L, %L, gen_random_uuid(), true)', :'code', 'Guest'),
                 '22023', null, 'practice phone cannot consume real invitation');
select accept_invite(:'code', 'Guest', gen_random_uuid(), false) as joined \gset
select throws_ok(:'add_phone', '42501', null, 'pending member cannot register device');
set local request.jwt.claims to :'owner_claims';
select caregiver_id as reviewed from members where log_id = :'log' and user_id = :'guest' \gset
select create_invite(:'log', false)->>'code' as next_code \gset
set local request.jwt.claims to :'guest_claims';
delete from members where log_id = :'log' and user_id = :'guest';
select accept_invite(:'next_code', 'Guest', gen_random_uuid(), false) as rejoined \gset
set local request.jwt.claims to :'owner_claims';
select throws_ok(format('select approve_member(%L,%L,%L)', :'log', :'guest', :'reviewed'), '22023', null,
                 'approval of withdrawn request cannot activate a new join');
select is((select status from members where log_id = :'log' and user_id = :'guest'), 'pending',
          'replacement request remains pending');
select caregiver_id as current_join from members where log_id = :'log' and user_id = :'guest' \gset
select approve_member(:'log', :'guest', :'current_join');
select throws_ok(:'add_phone', '42501', null, 'owner cannot register device for another member');
set local request.jwt.claims to :'guest_claims';
select lives_ok(:'add_phone', 'active member registers own device');
update devices set apns_token = 'synthetic-apns' where id = :'phone';
select is((select apns_token from devices where id = :'phone'), 'synthetic-apns', 'device owner can update and read token');
select register_widget_key(:'phone', sha256('synthetic-key'::bytea));
select is((select widget_key_hash from devices where id = :'phone'), sha256('synthetic-key'::bytea),
          'device owner can register widget key');
insert into activity_tokens(device_id, session_id, token) values (:'phone', :'session', 'first');
update activity_tokens set token = 'second' where device_id = :'phone' and session_id = :'session';
select is((select token from activity_tokens where device_id = :'phone'), 'second', 'device owner can rotate activity token');
select throws_ok(format('update devices set user_id = %L where id = %L', :'owner', :'phone'),
                 '42501', null, 'device owner cannot transfer device to another account');

set local request.jwt.claims to :'owner_claims';
select is_empty('select * from devices', 'log owner cannot read peer device');
select is_empty('select * from activity_tokens', 'log owner cannot read peer activity token');
select is_empty('update devices set apns_token = ''other'' returning 1', 'log owner cannot update peer device');
select is_empty('delete from devices returning 1', 'log owner cannot delete peer device');
select is_empty('update activity_tokens set token = ''other'' returning 1', 'log owner cannot rotate peer activity token');
select is_empty('delete from activity_tokens returning 1', 'log owner cannot delete peer activity token');
select throws_ok(format('insert into activity_tokens values (%L, gen_random_uuid(), %L)', :'phone', 'other'),
                 '42501', null, 'log owner cannot attach activity token to peer device');
select throws_ok(format('select register_widget_key(%L, sha256(%L::bytea))', :'phone', 'other-key'),
                 '42501', null, 'log owner cannot register widget key on peer device');

set local request.jwt.claims to :'guest_claims';
delete from activity_tokens where device_id = :'phone';
select is_empty('select * from activity_tokens', 'device owner can remove activity token');
insert into activity_tokens(device_id, session_id, token) values (:'phone', :'session', 'replacement');
insert into devices(id,log_id,user_id) values (:'spare', :'log', :'guest');
delete from devices where id = :'spare';
select is_empty(format('select 1 from devices where id = %L', :'spare'), 'device owner can delete device');
select jsonb_build_object('v', 2, 'id', gen_random_uuid(), 'type', 'bottle', 'at', 100,
                          'hlc', jsonb_build_array(100, 0), 'by', caregiver_id)::text as guest_line
from members where log_id = :'log' and user_id = :'guest' \gset
insert into events(log_id, line) values (:'log', :'guest_line');
select put_summary(:'log', '{"last_feed_at_ms":100}', 100, 0);

set local request.jwt.claims to :'owner_claims';
insert into devices(id, log_id, user_id) values (:'spare', :'log', :'owner');
insert into activity_tokens values (:'spare', :'session', 'synthetic-owner');
delete from members where log_id = :'log' and user_id = :'guest';
reset role;
-- Probe as postgres: an invisible row could still receive pushes.
select is_empty(format('select 1 from devices where id = %L', :'phone'), 'removing member removes push destination');
select is_empty(format('select 1 from activity_tokens where device_id = %L', :'phone'), 'removing member removes activity token');
select is((select count(*) from devices d join activity_tokens t on t.device_id = d.id where d.id = :'spare'),
          1::bigint, 'removing peer preserves owner device and token');
select is((select line from events where log_id = :'log'), :'guest_line', 'removal preserves former member entries');
set local role authenticated;
set local request.jwt.claims to :'guest_claims';
select ok(not is_member(:'log'), 'owner removed active member');
select is(membership_status(:'log', false), 'removed', 'removed member sees removed status');
select is_empty(format('select 1 from %I where %I = %L', relation, scope, :'log'), 'removal revokes reads of ' || relation)
from (values ('logs', 'id'), ('events', 'log_id'), ('summary', 'log_id'), ('members', 'log_id')) t(relation, scope);
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        (:'guest_line'::jsonb || jsonb_build_object('id', gen_random_uuid()))::text),
                 '42501', null, 'removed member cannot append');
select throws_ok(:'add_phone', '42501', null, 'removed member cannot re-register device');
select throws_ok(format('select register_widget_key(%L, sha256(%L::bytea))', :'phone', 'replacement-key'),
                 '42501', null, 'removed member cannot register another widget key');
select throws_ok(format('insert into activity_tokens values (%L, gen_random_uuid(), %L)', :'phone', 'replacement'),
                 '42501', null, 'removed member cannot re-register activity token');

select * from finish();
rollback;
