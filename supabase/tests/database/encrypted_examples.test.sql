begin;
\ir ../encrypted_log.psql

-- The app's tests read the same examples: this is the promise between app and server. Each one in the file runs here,
-- in its order, as the account it names.
\set raw `cat examples/encrypted_log.json 2>/dev/null || cat ../examples/encrypted_log.json`
create temporary table examples as
  select n, e->>'name' as name, e, false as ran from jsonb_array_elements(replace(replace(replace(replace(replace(:'raw',
    '<key check>', '\\x' || repeat('11', 32)), '<name of Anna>', '\\x01' || repeat('a0', 284)), '<name of Ben>', '\\x01' || repeat('b0', 284)),
    '<upload box>', '\\x01' || repeat('cc', 2076)), '<widget box>', '\\x01' || repeat('dd', 8220))::jsonb->'examples') with ordinality t(e, n);
create temporary table accounts as select key as name, value::uuid as id from jsonb_each_text(:'raw'::jsonb->'accounts');

-- An answer, or a refusal the way PostgREST sends it.
create function pg_temp.answer(e jsonb) returns jsonb language plpgsql as $$
declare
  found jsonb;
  detail text;
  hint text;
  statement text := case
    when e ? 'call' then format('select to_jsonb(public.%I(%s))', e->>'call',
      (select string_agg(format('%I => %L', key, value), ', ') from jsonb_each_text(e->'with')))
    when e ? 'read' then $q$ select coalesce(jsonb_agg(to_jsonb(t)), '[]') from (select log_id, id, box, created_at from public.uploads
      where log_id = '10000000-0000-4000-8000-000000000001' order by created_at) t $q$
    else format('select public.read_widget_box(sha256(%L))', e->'widget'->>'key') end;
begin
  perform pg_temp.sign_in((select id from accounts where name = e->>'by'));
  perform set_config('role', case when e ? 'widget' then 'service_role' else 'authenticated' end, true);
  execute statement into found;
  perform set_config('role', 'none', true);
  return jsonb_build_object('answer', found);
exception when others then
  get stacked diagnostics detail = pg_exception_detail, hint = pg_exception_hint;
  return jsonb_build_object('refusal', jsonb_build_object('code', sqlstate, 'message', sqlerrm,
    'details', nullif(detail, ''), 'hint', nullif(hint, '')));
end $$;
-- Runs what hasn't run yet, up to this one.
create function pg_temp.up_to(last text) returns setof text language plpgsql as $$
declare
  x record;
  got jsonb;
begin
  for x in select * from examples where not ran and n <= (select n from examples where name = last) order by n loop
    update examples set ran = true where n = x.n;
    got := pg_temp.answer(x.e);
    -- The one time that can't be set before.
    if x.name = 'start_log: started' and got->'answer'->'started_at_ms' = to_jsonb(floor(extract(epoch from now()) * 1000)::bigint) then
      got := jsonb_set(got, '{answer,started_at_ms}', x.e->'answer'->'started_at_ms');
    end if;
    -- The widget function makes 401 of null. 502 is its own, see its tests.
    if x.e->'widget'->>'status' is distinct from '502' then
      return next is(got, case when x.e ? 'refusal' then jsonb_build_object('refusal', x.e->'refusal')
        else jsonb_build_object('answer', x.e->'answer') end, x.name);
    end if;
  end loop;
end $$;
create function pg_temp.has_stored(account uuid, rows bigint) returns void language sql as $$
  insert into membership_private.stored values (account, $2, 0) on conflict (user_id) do update set rows = $2 $$;

-- Real IDs and codes are random, and times are now. Here they are the ones in the examples.
insert into membership_private.caregivers values (:'anna', '40000000-0000-4000-8000-000000000001'),
  (:'ben', '40000000-0000-4000-8000-000000000002');
select pg_temp.up_to('start_log: started');
update logs set created_at = '2027-01-01 00:00:00.123Z';
select pg_temp.up_to('start_log: name isn''t a box');
insert into logs(id, owner_id, key_check) select gen_random_uuid(), :'anna', sha256('key') from generate_series(1, 49);
select pg_temp.up_to('start_log: account owns 50 logs');
delete from logs where id <> :'log';

insert into logs(id, owner_id, key_check) values (:'log2', :'anna', sha256('key'));
insert into invites(log_id, code_hash, expires_at) select log, sha256(code::bytea), now() + interval '10 minutes'
  from (values (:'log'::uuid, '0123456789abcdef0123456789abcdef'), (:'log', '00000000000000000000000000000002'),
    (:'log2', '00000000000000000000000000000003'), (:'log', '00000000000000000000000000000004')) t(log, code);
select pg_temp.up_to('join_log: phone belongs to another log');
insert into membership_private.device_recovery(log_id, user_id, nonce_hash, practice)
  select :'log', :'ben', sha256(uuid_send(gen_random_uuid())), false from generate_series(1, 198);
select pg_temp.up_to('join_log: 200 phones on this log');
delete from logs where id = :'log2';

select pg_temp.up_to('add_upload: stored, first one, widget box taken');
update uploads set created_at = '2027-01-01 00:00:01.234567Z';
select pg_temp.up_to('add_upload: not a box, or a size there isn''t');
update uploads set created_at = '2027-01-01 00:00:02Z' where id = '30000000-0000-4000-8000-000000000002';
select pg_temp.has_stored(:'ben', 200000);
select pg_temp.up_to('add_upload: account is full');
insert into devices(id, log_id, user_id, widget_key_hash) values (gen_random_uuid(), :'log', :'ben', sha256('a phone of Ben'));
select pg_temp.up_to('put_widget_box: behind');
delete from widget_boxes;
select pg_temp.up_to('put_widget_box: account is full and the log has no widget box yet');
select pg_temp.has_stored(:'ben', 1);

insert into logs(id, owner_id, key_check) values (:'log3', :'anna', sha256('key'));
insert into members(log_id, user_id, caregiver_id, display_name, name_box, role, status)
  values (:'log3', :'anna', gen_random_uuid(), '-', pg_temp.box(285), 'owner', 'active');
insert into devices(id, log_id, user_id, widget_key_hash) values (gen_random_uuid(), :'log3', :'anna', sha256('a phone in an empty log'));
select pg_temp.up_to((select name from examples order by n desc limit 1));

select set_eq('select distinct e->>''call'' from examples where e ? ''call''', array['start_log', 'look_at_invite', 'join_log', 'my_logs',
  'my_log_by_nonce', 'log_status', 'log_people', 'add_upload', 'put_widget_box'], 'every function has examples');
select results_eq('select count(*), count(distinct name), bool_and(ran) from examples', 'select count(*), count(*), true from examples',
  'and every example ran once');
select * from finish();
rollback;
