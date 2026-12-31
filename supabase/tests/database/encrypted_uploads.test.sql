begin;
\ir ../encrypted_log.psql

\set phone '20000000-0000-4000-8000-000000000001'
\set tablet '20000000-0000-4000-8000-000000000002'
\set ben_phone '20000000-0000-4000-8000-000000000003'
\set u1 '30000000-0000-4000-8000-000000000001'
\set u2 '30000000-0000-4000-8000-000000000002'
\set u3 '30000000-0000-4000-8000-000000000003'
\set u4 '30000000-0000-4000-8000-000000000004'
create function pg_temp.add(id uuid, seen uuid default null, widget bytea default null, size int default 2077,
  log uuid default '10000000-0000-4000-8000-000000000001') returns text language sql as $$
  select concat_ws(' ', a->>'upload', a->>'widget_box') from public.add_upload(log, id, pg_temp.box(size), seen, widget) a $$;
create function pg_temp.offer(through uuid, fill text default 'ab') returns text language sql as $$
  select public.put_widget_box('10000000-0000-4000-8000-000000000001', through, pg_temp.box(8221, fill))->>'widget_box' $$;
-- What the widget function hears for a phone's key.
create function pg_temp.shown(key text) returns text language sql security definer as $$
  select concat_ws(' ', a->>'upload_id', substr(a->>'box', 5, 2)) from public.read_widget_box(sha256(key::bytea)) a $$;
create function pg_temp.marks() returns text language sql security definer as $$
  select format('%s for phones, %s for widgets', count(*) filter (where bg), count(*) filter (where not bg))
    from push_private.marks where taken_by is null $$;
create function pg_temp.sweep() returns setof text language plpgsql security definer as $$
declare
  jobs uuid[] := array(select public.push_dirty());
begin
  return query select kind || ' ' || right(device_id::text, 1) from public.push_deliveries where event_id = any(jobs) order by 1;
end $$;
-- This transaction has one time. Move the past instead.
create function pg_temp.wait(p_for interval) returns void language sql security definer as $$
  update public.devices set last_bg_push_at = last_bg_push_at - p_for, previous_bg_push_at = previous_bg_push_at - p_for,
    last_widget_push_at = last_widget_push_at - p_for $$;

-- What the tables take, whoever writes
select pg_temp.share(:'log');
create function pg_temp.table_takes(box bytea) returns boolean language plpgsql as $$
begin
  insert into public.uploads(log_id, id, box, created_by, created_at)
    values ('10000000-0000-4000-8000-000000000001', gen_random_uuid(), box, '00000000-0000-4000-8000-000000000001', clock_timestamp());
  return true;
exception when check_violation then
  return false;
end $$;
select ok(pg_temp.table_takes(pg_temp.box(size)), size || ' bytes fit')
from unnest(array[2077, 8221, 32797, 131101, 524317]) size;
select ok(not pg_temp.table_takes(pg_temp.box(size + more)), size + more || ' bytes don''t')
from unnest(array[2077, 8221, 32797, 131101, 524317]) size, unnest(array[-1, 1]) more;
create temporary table wrong(what text, box bytea);
insert into wrong values ('a readable line', convert_to(rpad('{"v":2,"type":"note","text":"Synthetic"}', 2077), 'UTF8')), ('nothing', ''),
  ('one byte', '\x01'), ('another version', '\x02' || substr(pg_temp.box(2077), 2)), ('no version', '\x00' || substr(pg_temp.box(2077), 2)),
  ('the size of a name', pg_temp.box(285));
grant select on wrong to authenticated;
select ok(not pg_temp.table_takes(box), 'an upload can''t be ' || what) from wrong;
delete from uploads;
insert into uploads values (:'log', :'u1', pg_temp.box(2077), :'anna', now());
select throws_ok(format('insert into widget_boxes values (%L, %L, %L, %L)', :'log', box, :'u1', :'anna'), '23514', null, 'a widget box can''t be ' || what)
from (select * from wrong union all values ('an upload', pg_temp.box(2077)), ('one byte more', pg_temp.box(8222)), ('one byte less', pg_temp.box(8220))) w;
delete from uploads;
delete from push_private.marks;
select caregiver_id as anna_id from members where user_id = :'anna' \gset
select caregiver_id as ben_id from members where user_id = :'ben' \gset

-- The functions refuse the same and don't repeat it.
set local role authenticated;
select pg_temp.sign_in(:'anna', :'phone');
create function pg_temp.refusal(statement text) returns text language plpgsql as $$
declare
  detail text;
begin
  execute statement;
  return 'none';
exception when others then
  get stacked diagnostics detail = pg_exception_detail;
  return concat_ws(' ', sqlstate, sqlerrm, nullif(detail, ''));
end $$;
select is(pg_temp.refusal(format('select add_upload(%L, %L, %L, null, null)', :'log', :'u1', box)), '23514 Invalid box', 'refused: ' || what)
from (select * from wrong union all values ('null', null::bytea)) w;
select is(pg_temp.refusal(format('select add_upload(%L, %L, pg_temp.box(2077), null, %L)', :'log', :'u1', pg_temp.box(2077))), '23514 Invalid box',
          'a wrong widget box refuses the upload too');
select is(pg_temp.refusal(format('select put_widget_box(%L, %L, %L)', :'log', :'u1', box)), '23514 Invalid box', 'refused as a widget box: ' || what)
from (select * from wrong union all values ('null', null::bytea)) w;
select is(pg_temp.refusal(format('select add_upload(%L, null, pg_temp.box(2077), null, null)', :'log')), '22004 Missing value', 'an upload needs an ID');
select is_empty('select id from uploads', 'nothing was stored');
select is(pg_temp.marks(), '0 for phones, 0 for widgets', 'and nobody told');

-- Uploads and their widget box
select is(pg_temp.offer(:'u1'), 'behind', 'an empty log has nothing to cover');
select is(pg_temp.add(:'u1', null, pg_temp.box(8221, 'a1')), 'stored taken', 'the first upload brings its widget box');
select results_eq('select id, box from uploads', format('values (%L::uuid, pg_temp.box(2077))', :'u1'), 'the upload is there');
select register_push_device_with_widget_key(:'phone', :'log', 'aa', :'anna_id', sha256('anna'));
select is(pg_temp.shown('anna'), :'u1' || ' a1', 'and covered');
select is(pg_temp.marks(), '1 for phones, 1 for widgets', 'one mark each');
select is(pg_temp.add(:'u1', null, pg_temp.box(8221, 'a2')), 'there not_taken', 'the same ID again changes nothing');
select is(pg_temp.add(:'u1', :'u1', pg_temp.box(8221, 'a2'), 8221), 'there not_taken', 'with another box and size neither');
select is(pg_temp.add(:'u1', null, '\x02', 3), 'there not_taken', 'or with something no box can be');
select pg_temp.sign_in(:'ben', :'ben_phone');
select is(pg_temp.add(:'u1'), 'there not_taken', 'nor from someone else');
select is((select octet_length(box) from uploads), 2077, 'the first one stays');
select is(pg_temp.shown('anna'), :'u1' || ' a1', 'with its widget box');
select is(pg_temp.marks(), '1 for phones, 1 for widgets', 'and marks nobody');

select is(pg_temp.add(:'u2', null, pg_temp.box(8221, 'b2')), 'stored not_taken', 'a phone that missed one: the upload counts, its widget box doesn''t');
select is(pg_temp.shown('anna'), :'u2', 'the newest upload shows without a box');
select is(pg_temp.marks(), '2 for phones, 1 for widgets', 'widgets have nothing new');
select is(pg_temp.offer(:'u1'), 'behind', 'a box for an older upload: behind');
select is(pg_temp.offer(gen_random_uuid()), 'behind', 'for one nobody has: behind');
select is(pg_temp.offer(null), 'behind', 'for none: behind');
select is(pg_temp.offer(:'u2', 'b3'), 'taken', 'for the newest: taken');
select is(pg_temp.offer(:'u2', 'b4'), 'covered', 'once');
select is(pg_temp.shown('anna'), :'u2' || ' b3', 'the first box stays');
select is(pg_temp.marks(), '2 for phones, 2 for widgets', 'only the one taken marks');
select is(pg_temp.add(:'u3', :'u2'), 'stored not_taken', 'an upload without a widget box');
select is(pg_temp.add(:'u4', :'u3', pg_temp.box(8221, 'b5')), 'stored taken', 'whoever sent the one before');
select is(pg_temp.shown('anna'), :'u4' || ' b5', 'covers again');
select is(pg_temp.marks(), '4 for phones, 3 for widgets', 'every stored upload marks, whatever it is');
reset role;
select results_eq('select id from uploads order by created_at', array[:'u1', :'u2', :'u3', :'u4']::uuid[], 'they are in the order they came');
select results_eq('select id, created_by from uploads where id in (' || quote_literal(:'u1') || ',' || quote_literal(:'u2') || ') order by created_at',
  format('values (%L::uuid, %L::uuid), (%L, %L)', :'u1', :'anna', :'u2', :'ben'), 'with who sent them');
select is((select count(distinct created_at) from uploads), 4::bigint, 'each at a time of its own');
-- A clock that was set back
update uploads set created_at = now() + interval '1 day' where id = :'u4';
set local role authenticated;
select is(pg_temp.add(gen_random_uuid(), :'u4', null), 'stored not_taken', 'an upload while the clock is behind');
select is((select count(*) from uploads where created_at > (select created_at from uploads where id = :'u4')), 1::bigint, 'still comes last');
reset role;
delete from uploads where created_at > now() + interval '1 day';
update uploads set created_at = clock_timestamp() where id = :'u4';

-- Only what a client needs
set local role authenticated;
select throws_ok(statement, '42501', null, 'no client: ' || statement) from unnest(array['select created_by from uploads', 'select * from widget_boxes',
  'update uploads set box = box', 'delete from uploads', 'delete from widget_boxes', 'select * from membership_private.caregivers', 'insert into uploads default values',
  'select read_widget_box(sha256(''anna''))', 'select membership_private.lock_caregiver(gen_random_uuid())']) statement;
set local role service_role;
select throws_ok(statement, '42501', null, 'not even the functions: ' || statement) from unnest(array['select * from uploads', 'select * from widget_boxes',
  'select my_logs()', 'delete from uploads']) statement;
select is(read_widget_box(sha256('anna'))->>'upload_id', :'u4', 'the widget function reads for a key');
select is(read_widget_box(sha256('nobody')), null, 'an unknown key gets nothing');
reset role;
-- A log of its own: the same ID there is another upload.
select pg_temp.share(:'log2');
set local role authenticated;
select is(pg_temp.add(:'u1', null, null, 2077, :'log2'), 'stored not_taken', 'logs don''t know each other''s uploads');
select is((select count(*) from uploads where log_id = :'log2'), 1::bigint, 'one there');

-- Who gets in. A second phone of the same account is the same account.
create function pg_temp.access(log uuid default '10000000-0000-4000-8000-000000000001') returns text language plpgsql as $$
begin
  perform public.add_upload(log, gen_random_uuid(), pg_temp.box(2077), null, null);
  return 'reads and writes ' || (select count(*) > 0 from public.uploads where log_id = log);
exception when insufficient_privilege then
  return sqlerrm || ', reads ' || (select count(*) from public.uploads where log_id = log)
    || ', ' || pg_temp.refusal(format('select put_widget_box(%L, gen_random_uuid(), pg_temp.box(8221))', log))
    || ', ' || pg_temp.refusal(format('select log_people(%L)', log));
end $$;
\set out 'Active membership required, reads 0, 42501 Active membership required, 42501 Active membership required'
select is(pg_temp.access(), 'reads and writes true', 'a member');
select pg_temp.sign_in(:'ben', :'tablet');
select register_push_device(:'tablet', :'log', 'cc', :'ben_id');
select is(pg_temp.access(), 'reads and writes true', 'the second phone of the same account');
select pg_temp.sign_in(:'cleo');
select is(pg_temp.access(), :'out', 'never a member');
select is(pg_temp.access(gen_random_uuid()), :'out', 'a log that isn''t there');
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select throws_ok('select * from uploads', '42501', null, 'signed out: reads nothing');
select throws_ok(format('select add_upload(%L, gen_random_uuid(), pg_temp.box(2077), null, null)', :'log'), '42501', null, 'and writes nothing');

-- A connection that was already open: Realtime asks the read rule again for each new row, as each account that listens.
reset role;
select coalesce(has_table_privilege(to_regclass('realtime.subscription'), 'insert')
  and has_table_privilege(to_regclass('realtime.subscription'), 'select')
  and has_function_privilege(to_regprocedure('realtime.apply_rls(jsonb,integer)'), 'execute'), false) as live \gset
create function pg_temp.hears(out heard text, out fields text[]) language plpgsql as $$
declare
  row_id uuid := gen_random_uuid();
begin
  insert into public.uploads values ('10000000-0000-4000-8000-000000000001', row_id, pg_temp.box(2077), '00000000-0000-4000-8000-000000000001', clock_timestamp());
  execute $q$ select string_agg(right(s::text, 1), ' ' order by s), array(select jsonb_object_keys(min(r.wal::text)::jsonb->'record') order by 1)
    from realtime.apply_rls(jsonb_build_object('action', 'I',
    'schema', 'public', 'table', 'uploads', 'timestamp', now(), 'pk', '[{"name":"log_id"},{"name":"id"}]'::jsonb,
    'columns', jsonb_build_array(
      jsonb_build_object('name', 'log_id', 'type', 'uuid', 'typeoid', 2950, 'value', '10000000-0000-4000-8000-000000000001'),
      jsonb_build_object('name', 'id', 'type', 'uuid', 'typeoid', 2950, 'value', $1),
      jsonb_build_object('name', 'box', 'type', 'bytea', 'typeoid', 17, 'value', '01ab'),
      jsonb_build_object('name', 'created_by', 'type', 'uuid', 'typeoid', 2950, 'value', gen_random_uuid()),
      jsonb_build_object('name', 'created_at', 'type', 'timestamptz', 'typeoid', 1184, 'value', now())))) r, unnest(r.subscription_ids) s $q$
    into heard, fields using row_id;
end $$;
\if :live
insert into realtime.subscription(subscription_id, entity, claims)
  select id, 'public.uploads', jsonb_build_object('sub', id, 'role', 'authenticated') from unnest(array[:'anna', :'ben', :'cleo']::uuid[]) id;
select results_eq('select * from pg_temp.hears()', $$ values ('1 2', array['box', 'created_at', 'id', 'log_id']) $$,
                  'Anna (1) and Ben (2) hear of a new upload, not who sent it. A stranger who listens hears nothing');
delete from members where log_id = :'log' and user_id = :'ben';
select is((pg_temp.hears()).heard, '1', 'removed: nothing more over the connection that was open');
\else
\warn 'Realtime''s own check isn''t open to tests here. The read rule it asks is tested below.'
select skip('no access to realtime.apply_rls', 2);
delete from members where log_id = :'log' and user_id = :'ben';
\endif
set local role authenticated;
select pg_temp.sign_in(:'ben', :'ben_phone');
select is(pg_temp.access(), :'out', 'removed');
select is(pg_temp.access(:'log2'), 'reads and writes true', 'his other log goes on');
delete from members where log_id = :'log2' and user_id = :'ben';
select is(pg_temp.access(:'log2'), :'out', 'left');
select pg_temp.sign_in(:'anna', :'phone');
select is(pg_temp.access(), 'reads and writes true', 'the owner goes on');
delete from logs where id = :'log2';
select is(pg_temp.access(:'log2'), :'out', 'log deleted');

-- Pushes: the same spacing as ever, whoever sent it stays quiet
reset role;
delete from push_private.marks;
delete from uploads;
insert into members(log_id, user_id, caregiver_id, display_name, name_box, role, status)
  values (:'log', :'ben', :'ben_id', '-', pg_temp.box(285), 'member', 'active');
delete from devices;
insert into devices(id, log_id, user_id, apns_token, widget_token, widget_key_hash) values (:'phone', :'log', :'anna', 'a1', 'b1', sha256('anna')),
  (:'tablet', :'log', :'anna', 'a2', 'b2', null), (:'ben_phone', :'log', :'ben', 'a3', 'b3', sha256('ben'));
set local role authenticated;
select pg_temp.sign_in(:'anna', upper(:'phone'));
select is(pg_temp.add(:'u1', null, pg_temp.box(8221)), 'stored taken', 'Anna saves on phone 1');
select results_eq('select * from pg_temp.sweep()', array['background 2', 'background 3', 'widget 2', 'widget 3'],
                  'her tablet and Ben''s phone get one push of each kind');
select pg_temp.add(:'u1', null, pg_temp.box(8221)) \g /dev/null
select is_empty('select * from pg_temp.sweep()', 'the same save again: none');
select pg_temp.sign_in(:'ben', :'ben_phone');
select is(pg_temp.add(:'u2', null, pg_temp.box(8221)), 'stored not_taken', 'Ben saves, one behind');
select results_eq('select * from pg_temp.sweep()', array['background 1'], 'only phones hear of it, and only the one that rested');
select is(pg_temp.offer(:'u2'), 'taken', 'his widget box follows');
select results_eq('select * from pg_temp.sweep()', array['widget 1'], 'a widget gets one per 30 seconds');
select pg_temp.wait('30 seconds');
select results_eq('select * from pg_temp.sweep()', array['background 2', 'widget 2'], 'the tablet''s turn comes');
select pg_temp.wait('30 seconds');
select pg_temp.sign_in(:'ben', :'tablet');
select pg_temp.add(gen_random_uuid(), :'u2') \g /dev/null
select results_eq('select * from pg_temp.sweep()', array['background 1', 'background 3'], 'naming the device of someone else silences nobody');
select is_empty('select * from pg_temp.sweep()', 'the third background push waits');
select pg_temp.wait('30 minutes');
select results_eq('select * from pg_temp.sweep()', array['background 2'], 'for half an hour');
select pg_temp.add(gen_random_uuid(), null, null, size) from unnest(array[2077, 8221, 32797, 131101, 524317]) size \g /dev/null
select is(pg_temp.marks(), '5 for phones, 0 for widgets', 'size makes no difference');

-- Reading for widgets ends with the membership.
select isnt(pg_temp.shown('ben'), '', 'Ben''s widget reads');
delete from members where log_id = :'log' and user_id = :'ben';
select is(pg_temp.shown('ben'), '', 'not after he left');

-- Limits per account: a year with 25 saves a day and three years imported fit, up to 200,000 rows and 150 MB.
reset role;
create function pg_temp.stored(account uuid) returns text language sql as $$
  select rows || ' rows, ' || bytes || ' bytes' from membership_private.stored where user_id = account $$;
create function pg_temp.has_stored(account uuid, rows bigint, bytes bigint) returns void language sql security definer as $$
  update membership_private.stored set rows = $2, bytes = $3 where user_id = $1 $$;
delete from logs;
select is(pg_temp.stored(:'anna'), '0 rows, 0 bytes', 'a deleted log frees all it took');
select pg_temp.share(:'log');
set local role authenticated;
select pg_temp.sign_in(:'anna');
select pg_temp.add(:'u1', null, pg_temp.box(8221)) \g /dev/null
select pg_temp.sign_in(:'ben');
select pg_temp.add(:'u2', :'u1', pg_temp.box(8221)) \g /dev/null
reset role;
select is(pg_temp.stored(:'anna'), format('2 rows, %s bytes', 2077 + 8221), 'an upload counts for who sent it, the log''s widget box for who brought the first');
select is(pg_temp.stored(:'ben'), '1 rows, 2077 bytes', 'a later widget box takes no more room');
set local role authenticated;
select pg_temp.has_stored(:'ben', 365 * 25 + 410, 365 * 25 * 2077 + 410 * 131101);
select is(pg_temp.add(gen_random_uuid(), null, null, 131101), 'stored not_taken', 'a year of saves and the last piece of the import fit');
select pg_temp.has_stored(:'ben', 199999, 150000000 - 2077);
select is(pg_temp.add(gen_random_uuid()), 'stored not_taken', 'up to both limits, exactly');
select pg_temp.has_stored(:'ben', 200000, 0);
select is(pg_temp.refusal(format('select add_upload(%L, %L, pg_temp.box(2077), null, null)', :'log', :'u3')),
          '54000 This account has reached its limit', 'one row more is refused');
select pg_temp.has_stored(:'ben', 1, 150000001 - 2077);
select is(pg_temp.refusal(format('select add_upload(%L, %L, pg_temp.box(2077), null, null)', :'log', :'u3')),
          '54000 This account has reached its limit', 'and one byte more');
select pg_temp.share(:'log2');
select pg_temp.has_stored(:'ben', 199999, 0);
select is(pg_temp.add(:'u3', null, pg_temp.box(8221), 2077, :'log2'), 'stored not_taken', 'room for one row: the upload goes in without its widget box');
reset role;
select is(pg_temp.stored(:'ben'), '200000 rows, 2077 bytes', 'and only it counts');
select results_eq(format('select bg from push_private.marks where log_id = %L and taken_by is null', :'log2'), array[true], 'or tells anyone');
set local role authenticated;
select is(pg_temp.refusal(format('select put_widget_box(%L, %L, pg_temp.box(8221))', :'log2', :'u3')),
          '54000 This account has reached its limit', 'the box alone is refused');
select pg_temp.sign_in(:'anna');
delete from logs where id = :'log2';
select pg_temp.sign_in(:'ben');
select pg_temp.has_stored(:'ben', 200000, 0);
select is(pg_temp.refusal(format('select put_widget_box(%L, (select id from uploads order by created_at desc limit 1), pg_temp.box(8221))', :'log')),
          'none', 'a widget box still replaces the one before');
select pg_temp.sign_in(:'anna');
select is(pg_temp.add(gen_random_uuid()), 'stored not_taken', 'others in the log go on');
select count(start_log(gen_random_uuid(), sha256('key'), pg_temp.box(285), gen_random_uuid())) from generate_series(1, 49) \g /dev/null
select is(pg_temp.refusal('select start_log(gen_random_uuid(), sha256(''key''), pg_temp.box(285), gen_random_uuid())'),
          '54000 This account has reached its limit', 'an account owns up to 50 logs');
select count(return_to_log(:'log', gen_random_uuid(), false)) from generate_series(1, 199) \g /dev/null
select pg_temp.code(:'log') as code \gset
select is(pg_temp.refusal(format('select join_log(%L, pg_temp.box(285), gen_random_uuid())', :'code')),
          '54000 This account has reached its limit', 'and comes to one log on up to 200 phones');
select is(look_at_invite(:'code')->>'log_id', :'log', 'a refused one keeps the code');

select * from finish();
rollback;
