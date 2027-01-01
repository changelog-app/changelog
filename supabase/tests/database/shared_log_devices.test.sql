begin;
\ir ../encrypted_log.psql
-- A phone belongs to one account in one log, and goes with the membership.

\set phone '30000000-0000-4000-8000-000000000001'
\set spare '30000000-0000-4000-8000-000000000002'
\set anna_phone '30000000-0000-4000-8000-000000000003'
\set session '40000000-0000-4000-8000-000000000001'
select pg_temp.share(:'log');
select caregiver_id as anna_id from members where user_id = :'anna' \gset
select caregiver_id as ben_id from members where user_id = :'ben' \gset
select format('insert into devices(id, log_id, user_id) values (%L, %L, %L)', :'phone', :'log', :'ben') as add_phone \gset

set local role authenticated;
select pg_temp.sign_in(:'anna');
select throws_ok(:'add_phone', '42501', null, 'the owner can''t register a phone for someone else');
select pg_temp.sign_in(:'ben');
select lives_ok(:'add_phone', 'a member registers their own');
update devices set apns_token = 'synthetic-apns' where id = :'phone';
select is((select apns_token from devices), 'synthetic-apns', 'changes and reads its token');
insert into activity_tokens values (:'phone', :'session', 'first');
update activity_tokens set token = 'second' where device_id = :'phone' and session_id = :'session';
select is((select token from activity_tokens), 'second', 'and the one of a timer');
select throws_ok(format('update devices set user_id = %L where id = %L', :'anna', :'phone'), '42501', null, 'but gives the phone to nobody');

-- Registering again, with or without a token
select register_push_device(:'spare', :'log', null, :'ben_id');
select is((select count(*) from devices where id = :'spare' and apns_token is null), 1::bigint, 'a widget can register before there is a token');
select register_push_device(:'spare', :'log', 'ab', :'ben_id');
select register_push_device(:'spare', :'log', null, :'ben_id');
select is((select apns_token from devices where id = :'spare'), 'ab', 'and again later without losing it');
select throws_ok(format('select register_push_device(%L, %L, '''', %L)', :'spare', :'log', :'ben_id'), '22023', null, 'an empty text is no token');
select throws_ok(format('select register_widget_key(%L, ''short''::bytea)', :'spare'), '22023', null, 'a widget key is a hash');
select register_widget_key(:'spare', sha256('ben'));
select is((select widget_key_hash from devices where id = :'spare'), sha256('ben'), 'a member registers one');

-- Nobody else's
select pg_temp.sign_in(:'anna');
select is_empty(statement, 'the owner: ' || statement) from unnest(array['select * from activity_tokens', 'update devices set apns_token = ''other'' returning 1',
  'delete from devices returning 1', 'update activity_tokens set token = ''other'' returning 1', 'delete from activity_tokens returning 1']) statement;
select throws_ok(statement, '42501', null, 'nor: ' || statement) from unnest(array[
  format('insert into activity_tokens values (%L, gen_random_uuid(), ''other'')', :'phone'),
  format('select register_widget_key(%L, sha256(''other''))', :'phone')]) statement;

-- Off this phone: sign-out and erase
select pg_temp.sign_in(:'ben');
delete from activity_tokens where device_id = :'phone';
select is_empty('select * from activity_tokens', 'a member takes a timer off');
insert into activity_tokens values (:'phone', :'session', 'third');
delete from devices where id = :'spare';
select is((select array_agg(id) from devices), array[:'phone'::uuid], 'and a phone');
set local role service_role;
select is(read_widget_box(sha256('ben')), null, 'whose widget key reads nothing anymore');

-- Removed
set local role authenticated;
select pg_temp.sign_in(:'ben');
select add_upload(:'log', gen_random_uuid(), pg_temp.box(2077), null, null) \g /dev/null
select pg_temp.sign_in(:'anna');
insert into devices(id, log_id, user_id) values (:'anna_phone', :'log', :'anna');
insert into activity_tokens values (:'anna_phone', :'session', 'synthetic-anna');
delete from members where log_id = :'log' and user_id = :'ben';
reset role;
-- Looked at as the owner of the tables: a hidden row could still get a push.
select is((select array_agg(d.id || t.token) from devices d join activity_tokens t on t.device_id = d.id), array[:'anna_phone' || 'synthetic-anna'],
          'phones and timers of someone removed are gone, the others stay');
select is((select count(*) from uploads where created_by = :'ben'), 1::bigint, 'and so do their uploads');
set local role authenticated;
select pg_temp.sign_in(:'ben');
select ok(not is_member(:'log'), 'removed');
select is_empty(format('select from %I where %I = %L', relation, scope, :'log'), 'reads nothing of ' || relation)
from (values ('logs', 'id'), ('members', 'log_id'), ('uploads', 'log_id'), ('devices', 'log_id')) t(relation, scope);
select throws_ok(statement, '42501', null, 'removed: ' || statement) from unnest(array[:'add_phone',
  format('select register_push_device(%L, %L, ''ab'', %L)', :'phone', :'log', :'ben_id'),
  format('select register_push_device_with_widget_key(%L, %L, ''ab'', %L, sha256(''new''))', :'phone', :'log', :'ben_id'),
  format('select register_timer_token(%L, %L, %L, ''ab'')', :'phone', :'log', :'ben_id'),
  format('select register_widget_key(%L, sha256(''new''))', :'phone'),
  format('insert into activity_tokens values (%L, gen_random_uuid(), ''new'')', :'phone')]) statement;

select * from finish();
rollback;
