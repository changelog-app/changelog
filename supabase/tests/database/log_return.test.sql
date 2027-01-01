begin;
\ir ../encrypted_log.psql
-- A new phone of someone in the log comes back without a code. Nobody else does, and every refusal reads the same.

\set phone '20000000-0000-4000-8000-000000000001'
\set new_phone '20000000-0000-4000-8000-000000000002'
select pg_temp.share(:'log');
select caregiver_id as anna_id from members where user_id = :'anna' \gset
select caregiver_id as ben_id from members where user_id = :'ben' \gset
select pg_temp.sign_in(:'cleo');
select start_log(:'log2', sha256('key'), pg_temp.box(285), :'phone') \g /dev/null
-- Someone without an Apple account can't come from the app. The functions check it anyway.
insert into members(log_id, user_id, caregiver_id, display_name, name_box, role, status)
  values (:'log', :'plain', gen_random_uuid(), '-', pg_temp.box(285), 'member', 'active');
create function pg_temp.bindings() returns bigint language sql security definer as $$
  select count(*) from membership_private.device_recovery $$;
select pg_temp.bindings() as bound \gset

set local role authenticated;
select pg_temp.sign_in(:'ben');
select throws_ok(format('select return_to_log(%L, %L, %L)', log, nonce, practice), '22023', 'No access to this log', 'refused: ' || what)
from (values ('another log', :'log2', gen_random_uuid(), false), ('one that isn''t there', gen_random_uuid()::text, gen_random_uuid(), false),
             ('practice', :'log', gen_random_uuid(), true), ('no nonce', :'log', null, false)) t(what, log, nonce, practice);
select pg_temp.sign_in(:'cleo');
select throws_ok(format('select return_to_log(%L, %L, false)', :'log', nonce), '22023', 'No access to this log', 'a stranger with ' || what)
from (values ('the log''s ID', gen_random_uuid()), ('a phone of their own log', :'phone'::uuid)) t(what, nonce);
select pg_temp.sign_in(:'plain');
select throws_ok(call, '42501', 'Sign in with Apple required', 'no Apple account: ' || call) from unnest(array[
  format('select return_to_log(%L, gen_random_uuid(), false)', :'log'), format('select * from members_on_several_devices(%L, false)', :'log')]) call;
set local request.jwt.claims to '{"role":"authenticated"}';
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', :'log'), '42501', null, 'nobody signed in');
select is(pg_temp.bindings(), :bound::bigint, 'no refusal registered a phone');

select pg_temp.sign_in(:'anna');
select is(return_to_log(:'log', :'new_phone', false), :'anna_id'::uuid, 'the owner comes back as herself');
select is(return_to_log(:'log', :'new_phone', false), :'anna_id'::uuid, 'twice is fine');
select is(log_status(:'log')->>'status', 'owner', 'and still owns it');
select is(my_log_by_nonce(:'new_phone')->>'log_id', :'log', 'her new phone finds the log from now on');
select is(pg_temp.bindings(), :bound::bigint + 1, 'registered once');
select pg_temp.sign_in(:'cleo');
select pg_temp.code(:'log2') as code \gset
select pg_temp.sign_in(:'anna');
select join_log(:'code', pg_temp.box(285), gen_random_uuid()) \g /dev/null
select throws_ok(format('select return_to_log(%L, %L, false)', :'log2', :'new_phone'), '22023', 'No access to this log',
                 'a phone in one log can''t claim another, although she is in both');

-- Who has more than one phone: a guess by push token
reset role;
insert into devices(id, log_id, user_id, apns_token) values (gen_random_uuid(), :'log', :'ben', 'g1'), (gen_random_uuid(), :'log', :'ben', null),
  (gen_random_uuid(), :'log', :'anna', 'o1'), (gen_random_uuid(), :'log2', :'anna', 'o2');
set local role authenticated;
select is_empty(format('select * from members_on_several_devices(%L, false)', :'log'), 'one without a token, or in another log, doesn''t count');
select throws_ok(format('select * from members_on_several_devices(%L, true)', :'log'), '42501', null, 'practice: refused');
reset role;
insert into devices(id, log_id, user_id, apns_token) values (gen_random_uuid(), :'log', :'ben', 'g2');
set local role authenticated;
select results_eq(format('select * from members_on_several_devices(%L, false)', :'log'), array[:'ben'::uuid], 'two with one do');

-- Leave and Remove end every phone of that person, and nobody else's.
select pg_temp.sign_in(:'ben');
select return_to_log(:'log', :'phone', false) \g /dev/null
select pg_temp.sign_in(:'anna');
delete from members where log_id = :'log' and user_id = :'ben';
reset role;
select results_eq(format('select distinct user_id from membership_private.device_recovery where log_id = %L', :'log'), array[:'anna'::uuid], 'both of his are gone');
select results_eq(format('select distinct user_id from devices where log_id = %L', :'log'), array[:'anna'::uuid], 'with their tokens');

select * from finish();
rollback;
