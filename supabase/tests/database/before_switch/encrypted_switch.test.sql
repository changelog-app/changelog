begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- The server step of the switch, on a database with readable logs. All of it is taken back.
\set anna '00000000-0000-4000-8000-000000000001'
\set ben '00000000-0000-4000-8000-000000000002'
\set cleo '00000000-0000-4000-8000-000000000003'
\set plain '00000000-0000-4000-8000-000000000004'
\set phone '20000000-0000-4000-8000-000000000001'
\set tablet '20000000-0000-4000-8000-000000000002'
\set ben_phone '20000000-0000-4000-8000-000000000003'
\set new_log '10000000-0000-4000-8000-000000000001'
insert into auth.users(id) values (:'anna'), (:'ben'), (:'cleo'), (:'plain');
insert into auth.identities(user_id, provider_id, provider, identity_data)
  select id, id::text, 'apple', jsonb_build_object('sub', id) from auth.users where id in (:'anna', :'ben', :'cleo');
create function pg_temp.sign_in(account uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', account, 'role', 'authenticated')::text, true) $$;
create function pg_temp.own_id(log uuid, account uuid) returns uuid language sql security definer as $$
  select caregiver_id from public.members where log_id = log and user_id = account $$;
create function pg_temp.line(caregiver uuid) returns text language sql as $$
  select jsonb_build_object('v', 2, 'id', gen_random_uuid(), 'type', 'bottle', 'at', 100, 'hlc', '[100,0]'::jsonb, 'by', caregiver)::text $$;

-- Anna on two phones shares with Ben. Cleo's request is from before 2026-12-20: pending.
set local role authenticated;
select pg_temp.sign_in(:'anna');
select create_log('Anna', :'phone', false) as log \gset
select return_to_log(:'log', :'tablet', false) as anna_id \gset
select create_invite(:'log', false)->>'code' as used, create_invite(:'log', false)->>'code' as open \gset
select register_push_device_with_widget_key(:'phone', :'log', 'aa', :'anna_id', sha256('anna'));
select add_events(:'log', array[pg_temp.line(:'anna_id')], null, '{"last_feed_at_ms":100}', 100, 0);
select put_birth_details(:'log', jsonb_build_object('sex', jsonb_build_object('id', gen_random_uuid(), 'value', 'female', 'wall', 1, 'counter', 0,
  'seen', '[]'::jsonb))) \g /dev/null
-- Practice, and Ben's log from before, ended
select create_log('Anna', gen_random_uuid(), true) as practice_log \gset
select pg_temp.sign_in(:'ben');
select create_log('Ben', gen_random_uuid(), false) as old_log \gset
select end_sharing(:'old_log', false) as old_end \gset
select accept_invite(:'used', 'Ben', :'ben_phone', false);
select pg_temp.own_id(:'log', :'ben') as ben_id \gset
reset role;
insert into members(log_id, user_id, caregiver_id, display_name, role, status) values (:'log', :'cleo', gen_random_uuid(), 'Cleo', 'member', 'pending');
-- Ben joined Anna's log after his own, although hers is older. She practiced last.
update logs set created_at = now() - interval '9 days' where id = :'log';
update members set created_at = now() - interval '2 days' where log_id = :'old_log';
update members set created_at = now() - interval '1 day' where log_id = :'log';
-- A log that is encrypted already stays as it is.
insert into logs(id, owner_id, key_check) values (:'new_log', :'cleo', sha256('key'));
insert into members(log_id, user_id, caregiver_id, display_name, name_box, role, status)
  values (:'new_log', :'cleo', gen_random_uuid(), '-', decode('01' || repeat('ab', 284), 'hex'), 'owner', 'active');
insert into membership_private.device_recovery values (:'new_log', :'cleo', sha256('cleo'), false);
insert into invites(log_id, code_hash, expires_at) values (:'new_log', sha256('open'), now() + interval '10 minutes');

create temporary table held(name text, row_data jsonb);
create function pg_temp.hold() returns void language plpgsql as $$
declare
  t regclass;
begin
  truncate held;
  for t in select c.oid from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where c.relkind = 'r' and n.nspname in ('public', 'membership_private', 'push_private') loop
    execute format('insert into held select %L, to_jsonb(x) from %s x', t, t);
  end loop;
end $$;
select pg_temp.hold();
create temporary table before as select * from held;

\ir ../../encrypted_switch.psql

-- It takes nothing away
select pg_temp.hold();
select results_eq('select name, count(*) from held where name <> ''membership_private.caregivers'' group by name order by name',
                  'select name, count(*) from before group by name order by name', 'every row is still there');
select set_eq('select name, row_data - array[''ended_at'', ''status'', ''nonce_hash'', ''expires_at''] from held where name <> ''membership_private.caregivers''',
              'select name, row_data - array[''ended_at'', ''status'', ''nonce_hash'', ''expires_at''] from before', 'and holds what it held');
select set_eq(format('select name, row_data from held where %L in (row_data->>''log_id'', row_data->>''id'')', :'new_log'),
              format('select name, row_data from before where %L in (row_data->>''log_id'', row_data->>''id'')', :'new_log'), 'an encrypted log is as it was');

-- Every readable log has ended, as with End sharing
select is_empty('select from logs where key_check is null and ended_at is null', 'no readable log goes on');
select is((select ended_at from logs where id = :'old_log'), :'old_end'::timestamptz, 'one that had ended keeps its time');
select is_empty('select from members where name_box is null and status = ''active''', 'nobody is active in one');
select is_empty('select from membership_private.recovery r join logs l on l.id = r.log_id where l.key_check is null and octet_length(nonce_hash) = 32
                 union all select from membership_private.device_recovery r join logs l on l.id = r.log_id where l.key_check is null and octet_length(nonce_hash) = 32',
                'no phone finds one');
select is_empty('select from invites i join logs l on l.id = i.log_id where l.key_check is null and i.consumed_by is null and i.expires_at > clock_timestamp()',
                'and no code opens one');
select results_eq('select user_id, caregiver_id from membership_private.caregivers order by user_id',
  format('values (%L::uuid, %L::uuid), (%L, %L), (%L, %L)', :'anna', :'anna_id', :'ben', :'ben_id', :'cleo', pg_temp.own_id(:'log', :'cleo')),
  'each account keeps the ID of the log it came to last, no practice');

-- What the last readable build asks: its phones, then its account
create function pg_temp.asks(log uuid) returns setof text language plpgsql as $$
declare
  nonce uuid;
begin
  foreach nonce in array array['20000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
      '20000000-0000-4000-8000-000000000003']::uuid[] loop
    return next is_empty(format('select * from membership_for_caregiver(%L, false)', nonce), 'no membership for this phone');
  end loop;
  return next is(membership_status(log, false), 'removed', 'status: removed');
  return next is(account_logs(false)->'logs', '[]', 'no log of this account');
  return next is_empty(format('select caregiver_id from members where log_id = %L', log), 'no enrollment');
  return next is_empty(format('select id, line, created_at from events where log_id = %L', log), 'no entries');
  return next is_empty('select id from logs', 'no list of ended logs');
  return next is_empty('select * from birth_details', 'no birth details');
  return next is_empty('select * from summary', 'no times');
end $$;
create function pg_temp.writes(log uuid, caregiver uuid) returns setof text language plpgsql as $$
declare
  change text;
begin
  foreach change in array array[
      format('insert into events(log_id, line) values (%L, %L)', log, pg_temp.line(caregiver)),
      format('select add_events(%L, array[%L], null, ''{"last_feed_at_ms":1}'', 200, 0)', log, pg_temp.line(caregiver)),
      format('select put_summary(%L, ''{"last_feed_at_ms":1}'', 200, 0)', log),
      format('select put_birth_details(%L, ''{}'')', log), 'update members set display_name = ''New''',
      'select create_log(''New'', gen_random_uuid(), false)', format('select end_sharing(%L, false)', log),
      format('select approve_member(%L, auth.uid())', log), format('select * from log_roster(%L, false)', log),
      format('select register_push_device(gen_random_uuid(), %L, ''aa'', %L)', log, caregiver),
      format('select * from members_on_several_devices(%L, false)', log)] loop
    return next throws_ok(change, '42501', null, 'refused: ' || change);
  end loop;
  return next throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', log), '22023', null, 'no way back');
  return next is_empty(format('delete from members where log_id = %L returning 1', log), 'nobody leaves or is removed');
  return next is_empty(format('delete from logs where id = %L returning 1', log), 'and the owner deletes nothing');
end $$;
set local role authenticated;
select pg_temp.sign_in(:'anna');
select pg_temp.asks(:'log');
select pg_temp.writes(:'log', :'anna_id');
select throws_ok(format('select create_invite(%L, false)', :'log'), '22023', null, 'no new code');
select is(account_logs(false)->>'was_in_log', 'true', 'her account was in a log');
select pg_temp.sign_in(:'ben');
select pg_temp.asks(:'log');
select pg_temp.writes(:'log', :'ben_id');
select pg_temp.asks(:'old_log');
select pg_temp.writes(:'old_log', pg_temp.own_id(:'old_log', :'ben'));
select throws_ok(format('select accept_invite(%L, ''Ben'', gen_random_uuid(), false)', :'open'), '42501', null, 'no old code lets anyone in');
select pg_temp.sign_in(:'cleo');
select is(membership_status(:'new_log', false), 'removed', 'the old questions never name an encrypted log');
select is(account_logs(false)->'logs', '[]', 'neither this one');
set local role service_role;
select is_empty('select * from read_widget(sha256(''anna''))', 'an old widget is told that its phone is gone');
set local role authenticated;
select pg_temp.sign_in(:'anna');
select results_eq('delete from devices returning id', array[:'phone'::uuid], 'a phone can still take itself off');
reset role;
-- What was past its checks when the switch came: the tables refuse it themselves.
select throws_ok(change, '42501', 'Sharing ended', 'too late: ' || change) from unnest(array[
  format('insert into events(log_id, line) values (%L, ''{}'')', :'log'), 'update events set line = line',
  format('insert into summary(log_id, hlc_w, hlc_c) values (%L, 1, 0) on conflict (log_id) do update set hlc_w = 300', :'log'),
  format('insert into birth_details(log_id, revision) values (%L, 9)', :'log'), 'update birth_details set revision = 9',
  format('insert into logs(owner_id) values (%L)', :'anna'), 'update members set display_name = ''Late'' where name_box is null',
  format('insert into members(log_id, user_id, caregiver_id, display_name, role, status) values (%L, %L, gen_random_uuid(), ''Late'', ''member'', ''active'')',
    :'log', :'plain')]) change;
select pg_temp.hold();
select set_eq('select name, row_data from held where name in (''events'', ''summary'', ''birth_details'')',
              'select name, row_data from before where name in (''events'', ''summary'', ''birth_details'')', 'nothing readable was added or changed');

-- The new way is open, to those ADR 0028 lists
create temporary table callers as select fn, who from (values
  ('start_log(uuid,bytea,bytea,uuid)'), ('look_at_invite(text)'), ('join_log(text,bytea,uuid)'), ('my_logs()'), ('my_log_by_nonce(uuid)'),
  ('log_status(uuid)'), ('log_people(uuid)'), ('add_upload(uuid,uuid,bytea,uuid,bytea)'), ('put_widget_box(uuid,uuid,bytea)'), ('read_widget_box(bytea)')) f(fn)
  cross join (values ('anon'), ('authenticated'), ('service_role')) w(who);
select is(has_function_privilege(who, fn, 'execute'), who = case fn when 'read_widget_box(bytea)' then 'service_role' else 'authenticated' end,
          who || ': ' || fn) from callers;
create function pg_temp.box(size int) returns bytea language sql as $$ select decode('01' || repeat('ab', size - 1), 'hex') $$;
\set fresh '10000000-0000-4000-8000-000000000002'
set local role authenticated;
select pg_temp.sign_in(:'anna');
select is(start_log(:'fresh', sha256('key'), pg_temp.box(285), :'phone')->>'caregiver_id', :'anna_id',
          'Anna starts before any membership, on the phone from before, and stays herself');
select create_invite(:'fresh', false)->>'code' as code \gset
select pg_temp.sign_in(:'ben');
select is(look_at_invite(:'code')->>'log_id', :'fresh', 'Ben looks at her code');
select is(join_log(:'code', pg_temp.box(285), :'ben_phone')->>'caregiver_id', :'ben_id', 'joins, and stays himself');
select is(jsonb_array_length(my_logs()), 1, 'he is in one log');
select is(my_log_by_nonce(:'ben_phone')->>'log_id', :'fresh', 'his phone finds it');
select is(log_status(:'log')->>'status', 'removed', 'the readable one is gone for the new questions too');
select is(jsonb_array_length(log_people(:'fresh')->'people'), 2, 'both are in it');
select is(add_upload(:'fresh', gen_random_uuid(), pg_temp.box(2077), null, pg_temp.box(8221))->>'widget_box', 'taken', 'he saves');
select throws_ok(call, '42501', 'Active membership required', 'not into a readable log: ' || call) from unnest(array[
  format('select add_upload(%L, gen_random_uuid(), pg_temp.box(2077), null, null)', :'log'),
  format('select put_widget_box(%L, gen_random_uuid(), pg_temp.box(8221))', :'log'), format('select log_people(%L)', :'log')]) call;
select throws_ok(format('select %s', call), '22023', 'Invalid invite', 'an old code: ' || call) from unnest(array[
  format('look_at_invite(%L)', :'open'), format('join_log(%L, pg_temp.box(285), gen_random_uuid())', :'open')]) call;
select pg_temp.sign_in(:'anna');
select is((select count(*) from uploads), 1::bigint, 'and she reads it');
select results_eq(format('delete from members where log_id = %L and user_id = %L returning caregiver_id', :'fresh', :'ben'), array[:'ben_id'::uuid], 'she can remove him');
select results_eq(format('delete from logs where id = %L returning id', :'fresh'), array[:'fresh'::uuid], 'and delete an encrypted log');

-- Delete account still takes everything of an account, the readable rows too.
set local role service_role;
delete from logs where owner_id = :'anna';
delete from members where user_id = :'anna';
reset role;
delete from auth.users where id = :'anna';
select is_empty(format('select from %s where log_id = %L', name, :'log'), 'Delete account: ' || name)
from unnest(array['members', 'events', 'summary', 'birth_details', 'invites', 'membership_private.device_recovery']) name;
select is((select count(*) from logs where id = :'old_log'), 1::bigint, 'others keep theirs');

select * from finish();
rollback;
