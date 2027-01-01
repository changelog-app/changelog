begin;
\ir ../encrypted_log.psql
-- One log never opens another, and what belongs to a log or a person goes with it. Anna has one log, Ben and Cleo are in
-- it. Cleo has one too, Ben is in both.

\set phone '30000000-0000-4000-8000-000000000001'
\set job '50000000-0000-4000-8000-000000000001'
create function pg_temp.join_as(account uuid, code text) returns void language sql as $$
  select pg_temp.sign_in(account); select public.join_log(code, pg_temp.box(285), gen_random_uuid()); $$;
select pg_temp.share(:'log');
select pg_temp.sign_in(:'anna');
select pg_temp.code(:'log') as cleo_code, pg_temp.code(:'log') as open_code \gset
select pg_temp.join_as(:'cleo', :'cleo_code');
select start_log(:'log2', sha256('key'), pg_temp.box(285), gen_random_uuid()) \g /dev/null
select pg_temp.code(:'log2') as ben_code \gset
select pg_temp.join_as(:'ben', :'ben_code');
-- The owner comes first whenever they joined, then the others by date.
update members set created_at = now() + case user_id when :'anna' then interval '2 hours' when :'ben' then interval '1 hour' else interval '0' end
  where log_id = :'log';

set local role authenticated;
select is(jsonb_path_query_array(log_people(:'log')->'people', '$[*].user_id'), jsonb_build_array(:'anna', :'cleo', :'ben'), 'people in order, for a member');
select is(jsonb_path_query_array(my_log_by_nonce(null)->'others', '$[*].user_id'), null, 'no nonce, no log');
select is((select jsonb_path_query_array(l->'others', '$[*].user_id') from jsonb_array_elements(my_logs()) l where l->>'log_id' = :'log'),
          jsonb_build_array(:'anna', :'cleo'), 'the same order without oneself');

-- Cleo owns a log, but not this one.
select pg_temp.sign_in(:'cleo');
select throws_ok(format('select create_invite(%L, %L)', log, practice), '42501', null, 'no code ' || what)
from (values ('for someone else''s log', :'log', false), ('for practice', :'log2', true)) t(what, log, practice);
select is_empty(format('delete from members where log_id = %L and user_id = %L returning 1', :'log', :'ben'), 'she removes nobody there');
select is_empty(format('delete from logs where id = %L returning 1', :'log'), 'and deletes nothing');
select throws_ok(statement, '42501', null, 'nor: ' || statement) from unnest(array['update members set role = ''owner''', 'update members set status = ''active''',
  'update members set name_box = null', 'update logs set owner_id = auth.uid()', 'insert into logs(owner_id) values (auth.uid())', 'delete from invites']) statement;
delete from members where user_id = :'ben';
select is((select count(*) from members where user_id = :'ben'), 1::bigint, 'removing Ben from hers leaves him in the other');

-- Leaving keeps open codes, being removed ends them (encrypted_logs.test.sql).
select pg_temp.sign_in(:'ben');
delete from members where log_id = :'log' and user_id = :'ben';
select is(look_at_invite(:'open_code')->>'log_id', :'log', 'who left can still use a code');

-- A used code stays used, also when the one who used it is gone.
reset role;
select is((select consumed_by from invites where code_hash = sha256(convert_to(:'cleo_code', 'UTF8'))), :'cleo'::uuid, 'a code remembers who used it');
delete from auth.users where id = :'ben';
select is_empty(format('select from invites where consumed_by = %L', :'ben'), 'Delete account takes the codes used');
select is((select count(*) from invites where log_id = :'log'), 2::bigint, 'the others stay: one used, one open');
set local role authenticated;
select pg_temp.sign_in(:'anna');
select throws_ok(format('select look_at_invite(%L)', :'cleo_code'), '22023', null, 'and opens nothing again');

-- End sharing with pushes under way
reset role;
insert into devices(id, log_id, user_id, apns_token) values (:'phone', :'log', :'anna', 'aa');
insert into activity_tokens values (:'phone', :'job', 'bb');
insert into push_jobs(event_id, log_id) values (:'job', :'log');
insert into push_deliveries(event_id, device_id, kind) values (:'job', :'phone', 'background');
insert into la_sessions(log_id, start_id, state, started_at_ms) values (:'log', :'job', 'open', 100);
insert into push_private.retired_channels(generation, log_id, channel_id, ended_at, audience) values (gen_random_uuid(), :'log', 'synthetic', now(), '[]');
set local role authenticated;
delete from logs where id = :'log';
reset role;
select is_empty(format('select from %s where log_id = %L', relation, :'log'), 'gone with the log: ' || relation)
from unnest(array['push_jobs', 'la_sessions', 'push_private.retired_channels', 'invites', 'devices', 'members']) relation;
select is_empty(format('select from activity_tokens where device_id = %L union all select from push_deliveries where event_id = %L', :'phone', :'job'),
                'with its timers and pushes');
select is((select count(*) from members where log_id = :'log2'), 1::bigint, 'the other log goes on');

select * from finish();
rollback;
