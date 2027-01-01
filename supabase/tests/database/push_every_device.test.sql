begin;
\ir ../encrypted_log.psql
-- Which phones an upload and a widget box reach, and how often. Anna has a phone and a tablet, Ben a phone.

\set phone '30000000-0000-4000-8000-000000000001'
\set tablet '30000000-0000-4000-8000-000000000002'
\set ben_phone '30000000-0000-4000-8000-000000000003'
select pg_temp.share(:'log');
select caregiver_id as ben_id from members where user_id = :'ben' \gset
insert into devices(id, log_id, user_id, apns_token, widget_token) values (:'phone', :'log', :'anna', 'a1', 'b1'),
  (:'tablet', :'log', :'anna', 'a2', 'b2'), (:'ben_phone', :'log', :'ben', 'a3', 'b3');
-- What the app sends: one request with the upload and its widget box. `device` null: it names none.
create function pg_temp.save(account uuid, device text, widget boolean default true) returns void language plpgsql as $$
declare
  log uuid := '10000000-0000-4000-8000-000000000001';
  newest uuid := (select id from public.uploads where log_id = log order by created_at desc limit 1);
begin
  perform pg_temp.sign_in(account, device);
  if device is null then
    perform set_config('request.headers', '{"accept":"*/*"}', true);
  end if;
  perform public.add_upload(log, gen_random_uuid(), pg_temp.box(2077), newest, case when widget then pg_temp.box(8221) end);
end $$;
-- Sweep, then name what each phone got.
create function pg_temp.sweep() returns setof text language plpgsql as $$
declare
  jobs uuid[] := array(select public.push_dirty());
begin
  return query select kind || ' ' || right(device_id::text, 1) from public.push_deliveries where event_id = any(jobs) order by 1;
end $$;
-- This transaction has one time. Move the past instead.
create function pg_temp.wait(p_for interval) returns void language sql as $$
  update public.devices set last_bg_push_at = last_bg_push_at - p_for, previous_bg_push_at = previous_bg_push_at - p_for,
    last_widget_push_at = last_widget_push_at - p_for $$;
create function pg_temp.sweeps_asked() returns bigint language sql as $$
  select count(*) from net.http_request_queue where convert_from(body, 'UTF8')::jsonb = '{"sweep":"dirty"}' $$;
create function pg_temp.reaches(variadic devices text[]) returns text[] language sql as $$
  select array_agg(kind || ' ' || d order by kind, d) from unnest(devices) d, unnest(array['background', 'widget']) kind $$;

-- Who wrote it
select pg_temp.save(:'anna', null);
select results_eq('select * from pg_temp.sweep()', pg_temp.reaches('1', '2', '3'), 'no device named: everyone, the one that saved too');
select pg_temp.wait('2 hours');
select pg_temp.save(:'anna', gen_random_uuid()::text);
select results_eq('select * from pg_temp.sweep()', pg_temp.reaches('1', '2', '3'), 'a phone that saves before it registers silences none');
select pg_temp.wait('2 hours');
select lives_ok(format('select pg_temp.save(%L, ''not a device'')', :'ben'), 'an odd name never holds up an upload');
select results_eq('select * from pg_temp.sweep()', pg_temp.reaches('1', '2', '3'), 'and everyone hears of it');

-- A push that went out after an upload began doesn't count as news of it.
select pg_temp.wait('2 hours');
update devices set last_bg_push_at = now() + interval '1 second' where id = :'tablet';
select pg_temp.save(:'ben', :'ben_phone', false);
select results_eq('select * from pg_temp.sweep()', array['background 1'], 'inside the gap the tablet waits');
select ok((select bg_dirty from devices where id = :'tablet'), 'and stays due');

-- Eight uploads, one a minute, then quiet
update devices set last_bg_push_at = null, previous_bg_push_at = null, bg_dirty = false;
create temporary table sent(at_minute int);
do $$
begin
  for minute in 0..150 loop
    if minute < 8 then update public.devices set bg_dirty = true; end if;
    insert into sent select minute from pg_temp.sweep() s where s = 'background 2';
    perform pg_temp.wait('1 minute');
  end loop;
end $$;
select results_eq('select at_minute from sent order by 1', array[0, 1, 31], 'two background pushes at once, the rest 30 minutes later');
select is_empty('select from generate_series(0, 150) t where (select count(*) from sent where at_minute between t and t + 59) > 3',
                'never more than three in an hour');

-- Gone phones
update devices set last_bg_push_at = null, last_widget_push_at = null, bg_dirty = false, widget_dirty = false;
delete from devices where id = :'tablet';
select pg_temp.save(:'ben', :'ben_phone');
select results_eq('select * from pg_temp.sweep()', pg_temp.reaches('1'), 'one that signed out gets nothing, the other of that account does');
select pg_temp.save(:'anna', :'phone');
delete from members where log_id = :'log' and user_id = :'ben';
select is_empty('select * from pg_temp.sweep()', 'someone removed gets nothing, not even for an upload from before');
select pg_temp.wait('2 hours');
select pg_temp.save(:'anna', :'phone');
select is_empty('select * from pg_temp.sweep()', 'nor for one after');

-- Every change asks for a sweep. Requests stay uncommitted here: nothing reaches the network.
insert into devices(id, log_id, user_id, apns_token, widget_token) values (:'tablet', :'log', :'anna', 'a2', 'b2');
select vault.create_secret('https://aaaaaaaaaaaaaaaaaaaa.supabase.co', 'project_url');
select vault.create_secret('synthetic-hook', 'push_hook_secret');
select pg_temp.save(:'anna', :'phone', false);
select is(pg_temp.sweeps_asked(), 1::bigint, 'an upload wakes the sweep at once');
select push_private.sweep();
select is(pg_temp.sweeps_asked(), 2::bigint, 'the one each minute sees a mark nobody took');
select results_eq('select * from pg_temp.sweep()', array['background 2'], 'it goes out');
select put_widget_box(:'log', (select id from uploads order by created_at desc limit 1), pg_temp.box(8221)) \g /dev/null
select is(pg_temp.sweeps_asked(), 3::bigint, 'so does a widget box that comes later');
select results_eq('select * from pg_temp.sweep()', array['widget 2'], 'and its push');

-- Marks don't outlast what they announce.
select is_empty('select from push_private.marks where taken_by is null or skip_pair is not null', 'a sweep takes every mark and forgets who wrote');
savepoint failed_upload;
select pg_temp.save(:'anna', :'phone');
select is((select count(*) from push_private.marks where taken_by is null), 2::bigint, 'an upload and its widget box leave one mark each');
rollback to failed_upload;
select is_empty('select from push_private.marks where taken_by is null', 'one that is taken back leaves none');
delete from devices where id <> :'phone';
select pg_temp.save(:'anna', :'phone');
select is_empty('select * from pg_temp.sweep()', 'nobody to tell: no push');
select is_empty('select from push_private.marks where taken_by is null', 'and no mark left behind');
delete from push_jobs;
select is_empty('select from push_private.marks', 'marks go with their job');
select ok(not has_table_privilege(who, 'push_private.marks', 'select, insert, update, delete'), who || ' can''t touch marks')
from unnest(array['anon', 'authenticated', 'service_role']) who;

select * from finish();
rollback;
