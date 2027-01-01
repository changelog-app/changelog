begin;
\ir ../encrypted_log.psql
-- Encrypted logs once the readable rows are deleted (ADR 0028, step 4). The other tests run with the old tables in place.
drop table events, summary, birth_details cascade;

\set ben_phone '20000000-0000-4000-8000-000000000003'
select pg_temp.share(:'log');
select caregiver_id as ben_id from members where user_id = :'ben' \gset
set local role authenticated;
select pg_temp.sign_in(:'anna');
select pg_temp.code(:'log') as code, pg_temp.code(:'log') as again \gset
select pg_temp.sign_in(:'cleo');
select lives_ok(format('select join_log(%L, pg_temp.box(285), gen_random_uuid())', :'code'), 'join');
select pg_temp.sign_in(:'ben');
select is(add_upload(:'log', gen_random_uuid(), pg_temp.box(2077), null, pg_temp.box(8221))->>'widget_box', 'taken', 'save');
select lives_ok(format('select register_push_device(%L, %L, ''aa'', %L)', :'ben_phone', :'log', :'ben_id'), 'register a phone');
select pg_temp.sign_in(:'cleo');
select results_eq(format('delete from members where log_id = %L and user_id = %L returning user_id', :'log', :'cleo'), array[:'cleo'::uuid], 'Leave');
select is(log_status(:'log')->>'status', 'removed', 'she is out');
select pg_temp.sign_in(:'anna');
select results_eq(format('delete from members where log_id = %L and user_id = %L returning caregiver_id', :'log', :'ben'), array[:'ben_id'::uuid], 'Remove');
select throws_ok(format('select look_at_invite(%L)', :'again'), '22023', null, 'which ends open codes');
select pg_temp.sign_in(:'ben');
select is(log_status(:'log')->>'status', 'removed', 'he is out');
select is_empty('select id from uploads', 'and reads nothing');
select is_empty('select * from devices', 'with his phone');
select pg_temp.sign_in(:'anna');
select is((select count(*) from uploads), 1::bigint, 'the log goes on');
select results_eq(format('delete from logs where id = %L returning id', :'log'), array[:'log'::uuid], 'End sharing');
select start_log(:'log2', sha256('key'), pg_temp.box(285), gen_random_uuid()) \g /dev/null
set local role service_role;
delete from logs where owner_id = :'anna';
delete from members where user_id = :'anna';
reset role;
select lives_ok(format('delete from auth.users where id = %L', :'anna'), 'Delete account');
select is_empty('select from logs', 'nothing is left');

select * from finish();
rollback;
