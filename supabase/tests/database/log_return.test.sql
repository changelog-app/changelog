begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as guest, gen_random_uuid() as removed, gen_random_uuid() as gone,
       gen_random_uuid() as stranger, gen_random_uuid() as plain, gen_random_uuid() as other_owner,
       gen_random_uuid() as owner_phone, gen_random_uuid() as guest_phone,
       gen_random_uuid() as owner_new, gen_random_uuid() as guest_new,
       gen_random_uuid() as other_phone, gen_random_uuid() as ended_phone \gset
insert into auth.users(id) select unnest(array[:'owner', :'guest', :'removed', :'gone', :'stranger', :'plain', :'other_owner']::uuid[]);
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest', :'removed', :'gone', :'stranger', :'other_owner');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims,
       json_build_object('sub', :'removed', 'role', 'authenticated')::text as removed_claims,
       json_build_object('sub', :'gone', 'role', 'authenticated')::text as gone_claims,
       json_build_object('sub', :'stranger', 'role', 'authenticated')::text as stranger_claims,
       json_build_object('sub', :'plain', 'role', 'authenticated')::text as plain_claims,
       json_build_object('sub', :'other_owner', 'role', 'authenticated')::text as other_claims \gset

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', :'owner_phone', false) as log \gset
select caregiver_id as owner_id from members where log_id = :'log' and user_id = :'owner' \gset
select create_invite(:'log', false)->>'code' as guest_code, create_invite(:'log', false)->>'code' as removed_code,
       create_invite(:'log', false)->>'code' as gone_code \gset
set local request.jwt.claims to :'guest_claims';
select accept_invite(:'guest_code', 'Guest', :'guest_phone', false);
select caregiver_id as guest_id from members where log_id = :'log' and user_id = :'guest' \gset
set local request.jwt.claims to :'removed_claims';
select accept_invite(:'removed_code', 'Removed', gen_random_uuid(), false);
set local request.jwt.claims to :'gone_claims';
select accept_invite(:'gone_code', 'Gone', gen_random_uuid(), false);
delete from members where log_id = :'log' and user_id = :'gone';
set local request.jwt.claims to :'owner_claims';
delete from members where log_id = :'log' and user_id = :'removed';
set local request.jwt.claims to :'other_claims';
select create_log('Other', :'other_phone', false) as other \gset
select create_log('Other', :'ended_phone', false) as ended \gset
select end_sharing(:'ended', false);
reset role;
-- A member without an Apple identity can't come from the app. The functions check it anyway.
insert into members(log_id, user_id, caregiver_id, display_name, role, status)
  values (:'log', :'plain', gen_random_uuid(), 'Plain', 'member', 'active');
create temporary table before as select count(*) as bindings from membership_private.device_recovery;

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select is(account_logs(false)->'logs'->0->>'log_id', :'log', 'owner finds the log');
select is(account_logs(false)->'logs'->0->>'join_id', :'owner_id', 'owner keeps the join ID');
select ok(account_logs(false)->'logs'->0->'others' @> '["Guest", "Plain"]'::jsonb
          and jsonb_array_length(account_logs(false)->'logs'->0->'others') = 2, 'only the other active members are named');
select is(jsonb_array_length(account_logs(false)->'logs'), 1, 'one log per membership');
select is(account_logs(true), '{"logs": [], "was_in_log": false}'::jsonb, 'a practice lookup never shows a real log');
set local request.jwt.claims to :'guest_claims';
select is(account_logs(false)->'logs'->0->>'join_id', :'guest_id', 'member keeps the join ID');
select is(account_logs(false)->'logs'->0->'others'->>0, 'Owner', 'owner is named first');

-- Every refusal reads the same, whatever the reason.
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), %L)', log, practice),
                 '22023', 'No access to this log', 'member refused: ' || reason)
from (values ('another log', :'other', false), ('an ended log', :'ended', false), ('an invented log', gen_random_uuid()::text, false),
             ('wrong practice flag', :'log', true)) t(reason, log, practice);
select throws_ok(format('select return_to_log(%L, null, false)', :'log'), '22023', 'No access to this log', 'nonce required');
set local request.jwt.claims to :'removed_claims';
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', :'log'), '22023', 'No access to this log', 'removed refused');
select is(account_logs(false), '{"logs": [], "was_in_log": true}'::jsonb, 'removed account learns only that it was in a log');
set local request.jwt.claims to :'gone_claims';
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', :'log'), '22023', 'No access to this log', 'left refused');
select is(account_logs(false), '{"logs": [], "was_in_log": true}'::jsonb, 'an account that left learns the same');
select is(account_logs(true)->>'was_in_log', 'false', 'practice and real history stay apart');
set local request.jwt.claims to :'stranger_claims';
select throws_ok(format('select return_to_log(%L, %L, false)', :'log', :'guest_phone'), '22023', 'No access to this log',
                 'the right log ID and nonce of a member are not enough');
select is(account_logs(false), '{"logs": [], "was_in_log": false}'::jsonb, 'never a member: nothing to say');
select throws_ok(format('select * from members_on_several_devices(%L, false)', :'log'), '42501', null, 'outsider gets no device hint');
set local request.jwt.claims to :'other_claims';
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', :'ended'), '22023', 'No access to this log',
                 'the owner cannot come back to an ended log');
select is(jsonb_array_length(account_logs(false)->'logs'), 1, 'an ended log is not offered');
select is(account_logs(false)->>'was_in_log', 'true', 'an ended log counts as history');
select throws_ok(format('select * from members_on_several_devices(%L, false)', :'ended'), '42501', null, 'ended log gives no hint');
set local request.jwt.claims to :'plain_claims';
select throws_ok(call, '42501', 'Sign in with Apple required', 'Apple identity required: ' || call)
from unnest(array['select account_logs(false)', format('select return_to_log(%L, gen_random_uuid(), false)', :'log'),
                  format('select * from members_on_several_devices(%L, false)', :'log')]) call;
set local request.jwt.claims to '{"role":"authenticated"}';
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', :'log'), '42501', null, 'no user, no return');
reset role;
select is((select count(*) from membership_private.device_recovery), (select bindings from before), 'no refusal registered a phone');

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select is(return_to_log(:'log', :'owner_new', false), :'owner_id'::uuid, 'owner returns under the same join ID');
select is(return_to_log(:'log', :'owner_new', false), :'owner_id'::uuid, 'a repeat is harmless');
select results_eq(format('select log_id, join_id from membership_for_caregiver(%L, false)', :'owner_new'),
                  format('values (%L::uuid, %L::uuid)', :'log', :'owner_id'), 'the new phone is known from now on');
select is(membership_status(:'log', false), 'owner', 'role unchanged');
set local request.jwt.claims to :'guest_claims';
select is(return_to_log(:'log', :'guest_new', false), :'guest_id'::uuid, 'member returns under the same join ID');
select is((select display_name from members where log_id = :'log' and user_id = :'guest'), 'Guest', 'name unchanged');
select is((select count(*) from members where log_id = :'log'), 3::bigint, 'nobody new in the log');
set local request.jwt.claims to :'other_claims';
select throws_ok(format('select return_to_log(%L, %L, false)', :'log', :'other_phone'), '22023', 'No access to this log', 'other account refused');
reset role;
insert into members(log_id, user_id, caregiver_id, display_name, role, status)
  values (:'other', :'guest', gen_random_uuid(), 'Guest', 'member', 'active');
set local role authenticated;
set local request.jwt.claims to :'guest_claims';
select is(jsonb_array_length(account_logs(false)->'logs'), 2, 'every active log is offered');
select throws_ok(format('select return_to_log(%L, %L, false)', :'other', :'guest_new'), '22023', 'No access to this log',
                 'a phone bound to one log cannot claim another');
reset role;
select is((select count(*) from membership_private.device_recovery), (select bindings + 2 from before), 'one binding per new phone');

insert into devices(id, log_id, user_id, apns_token) values
  (gen_random_uuid(), :'log', :'guest', 'g1'), (gen_random_uuid(), :'log', :'guest', null),
  (gen_random_uuid(), :'log', :'owner', 'o1');
set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select is_empty(format('select * from members_on_several_devices(%L, false)', :'log'), 'one token is one phone');
reset role;
insert into devices(id, log_id, user_id, apns_token) values (gen_random_uuid(), :'log', :'guest', 'g2');
set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select results_eq(format('select * from members_on_several_devices(%L, false)', :'log'), format('values (%L::uuid)', :'guest'),
                  'two tokens show the account');
select throws_ok(format('select * from members_on_several_devices(%L, true)', :'log'), '42501', null, 'wrong practice flag gives no hint');

delete from members where log_id = :'log' and user_id = :'guest';
set local request.jwt.claims to :'guest_claims';
select is_empty(format('select * from membership_for_caregiver(%L, false)', nonce), 'Remove ends every phone')
from (values (:'guest_phone'), (:'guest_new')) t(nonce);
select throws_ok(format('select return_to_log(%L, %L, false)', :'log', :'guest_new'), '22023', 'No access to this log',
                 'a removed phone cannot bring itself back');
reset role;
select is_empty(format('select from devices where log_id = %L and user_id = %L', :'log', :'guest'), 'Remove clears both devices');

select * from finish();
rollback;
