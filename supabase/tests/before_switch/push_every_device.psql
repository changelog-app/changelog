begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- One account on a phone and a tablet, a second account on one phone.
select gen_random_uuid() as owner, gen_random_uuid() as peer, gen_random_uuid() as log,
       gen_random_uuid() as cg, gen_random_uuid() as pcg, gen_random_uuid() as phone,
       gen_random_uuid() as tablet, gen_random_uuid() as partner \gset
insert into auth.users(id) values (:'owner'), (:'peer');
insert into logs(id,owner_id,practice) values (:'log',:'owner',true);
insert into members(log_id,user_id,caregiver_id,display_name,role,status)
  values (:'log',:'owner',:'cg','A','owner','active'), (:'log',:'peer',:'pcg','B','member','active');
insert into devices(id,log_id,user_id,apns_token,widget_token) values
  (:'phone',:'log',:'owner','a1','b1'), (:'tablet',:'log',:'owner','a2','b2'), (:'partner',:'log',:'peer','a3','b3');

create sequence pg_temp.clock;
create function pg_temp.sign_in(p_user uuid, p_device text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub',p_user,'role','authenticated')::text, true);
  perform set_config('request.headers', case when p_device is null then '{"accept":"*/*"}'
    else jsonb_build_object('x-device-id', p_device)::text end, true);
end;
$$;
-- What the app sends: a batch of entries, then the times a widget shows. No device through build 2489.
create function pg_temp.upload(p_log uuid, p_user uuid, p_device text, variadic p_types text[]) returns void
language plpgsql as $$
begin
  perform pg_temp.sign_in(p_user, p_device);
  insert into events(log_id,line,created_by) select p_log, jsonb_build_object('v',2,'id',gen_random_uuid(),
      'by',m.caregiver_id,'at',1,'hlc','[1,0]'::jsonb,'type',t)::text, p_user
    from members m, unnest(p_types) t where m.log_id = p_log and m.user_id = p_user;
end;
$$;
create function pg_temp.publish(p_log uuid, p_user uuid, p_device text, p_feed bigint) returns void
language plpgsql as $$
begin
  perform pg_temp.sign_in(p_user, p_device);
  perform put_summary(p_log, jsonb_build_object('last_feed_at_ms',p_feed), nextval('pg_temp.clock'), 0);
end;
$$;
-- Sweep, then name what each device got.
create function pg_temp.sweep() returns setof text language plpgsql as $$
declare
  jobs uuid[] := array(select push_dirty());
begin
  return query select kind || ' ' || device_id from push_deliveries where event_id = any(jobs);
end;
$$;
create function pg_temp.each(variadic p_devices uuid[]) returns text language sql as $$
  select 'values ' || string_agg(format('(%L)', kind || ' ' || device), ',')
    from unnest(p_devices) device, unnest(array['background','widget']) kind;
$$;
-- This transaction has one time. Move the past instead.
create function pg_temp.wait(p_for interval) returns void language sql as $$
  update devices set last_bg_push_at = last_bg_push_at - p_for, previous_bg_push_at = previous_bg_push_at - p_for,
    last_widget_push_at = last_widget_push_at - p_for;
$$;

select pg_temp.upload(:'log',:'owner',upper(:'phone'),'nursingStart','nursingSwitch','nursingStop');
select pg_temp.publish(:'log',:'owner',:'phone',10);
select set_eq('select * from pg_temp.sweep()', pg_temp.each(:'tablet',:'partner'),
  'a finished session is one push of each kind, to the account''s other device and the partner');
select is_empty('select * from pg_temp.sweep()', 'and only once');
select pg_temp.wait('2 hours');
select pg_temp.publish(:'log',:'peer',:'partner',10);
select is_empty('select * from pg_temp.sweep()', 'the same times published again send nothing');

-- One upload can overlap another, so its summary can miss the other's entry.
select pg_temp.upload(:'log',:'peer',:'partner','bottle');
select pg_temp.publish(:'log',:'owner',:'phone',5);
select set_eq('select * from pg_temp.sweep() s where s like ''widget%''',
  format('values (%L),(%L)', 'widget ' || :'tablet', 'widget ' || :'partner'), 'a partial summary reaches widgets');
select pg_temp.wait('30 seconds');
select pg_temp.publish(:'log',:'peer',:'partner',20);
select set_eq('select * from pg_temp.sweep() s where s like ''widget%''',
  format('values (%L),(%L)', 'widget ' || :'phone', 'widget ' || :'tablet'), 'so does the corrected one');
select pg_temp.wait('2 hours');
update devices set last_bg_push_at = now() + interval '1 second' where id = :'tablet';
select pg_temp.upload(:'log',:'peer',:'partner','bottle');
select is_empty('select * from pg_temp.sweep() s where s like ''%'' || ' || quote_literal(:'tablet'), 'inside the gap it waits');
select ok((select bg_dirty from devices where id = :'tablet'), 'a push sent after an entry''s transaction began never covers it');
update devices set last_bg_push_at = null, bg_dirty = false;

-- Builds through 2489 name no device: two, then three devices.
delete from devices where id = :'tablet';
select pg_temp.upload(:'log',:'owner',null,'bottle');
select pg_temp.publish(:'log',:'owner',null,30);
select set_eq('select * from pg_temp.sweep()', pg_temp.each(:'phone',:'partner'), '2489 with two devices: both, once each');
insert into devices(id,log_id,user_id,apns_token,widget_token) values (:'tablet',:'log',:'owner','a2','b2');
select pg_temp.wait('2 hours');
select pg_temp.upload(:'log',:'owner',null,'bottle');
select pg_temp.publish(:'log',:'owner',null,40);
select set_eq('select * from pg_temp.sweep()', pg_temp.each(:'phone',:'tablet',:'partner'), '2489 with three devices: all, once each');
-- A phone can upload before it registers. Its tablet still hears.
delete from devices where id in (:'phone',:'partner');
select pg_temp.wait('2 hours');
select pg_temp.upload(:'log',:'owner',null,'bottle');
select pg_temp.publish(:'log',:'owner',null,50);
select set_eq('select * from pg_temp.sweep()', pg_temp.each(:'tablet'), 'an unregistered writer does not cost its tablet the push');
insert into devices(id,log_id,user_id,apns_token,widget_token)
  values (:'phone',:'log',:'owner','a1','b1'), (:'partner',:'log',:'peer','a3','b3');

select pg_temp.wait('2 hours');
select pg_temp.upload(:'log',:'peer',:'tablet','bottle');
select set_eq('select * from pg_temp.sweep()', format('values (%L),(%L),(%L)', 'background ' || :'phone', 'background ' || :'tablet',
  'background ' || :'partner'), 'a member cannot silence another account''s device');
select lives_ok(format('select pg_temp.upload(%L,%L,%L,%L)', :'log',:'peer','not a device','bottle'), 'a bad device never blocks an entry');

-- Eight entries, one a minute from each of the first eight minutes, then a quiet hour.
update devices set last_bg_push_at = null, previous_bg_push_at = null, bg_dirty = false;
create temp table sent(at_minute int);
do $$
begin
  for minute in 0..150 loop
    if minute < 8 then update devices set bg_dirty = true; end if;
    insert into sent select minute from pg_temp.sweep() s where s like 'background%' limit 1;
    perform pg_temp.wait('1 minute');
  end loop;
end;
$$;
select results_eq('select at_minute from sent order by 1', array[0,1,31], 'two background pushes at once, the rest 30 minutes later');
select ok(not exists(select from generate_series(0,150) t where (select count(*) from sent where at_minute between t and t+59) > 3),
  'never more than three in an hour');

-- Sign-out and erase delete the device. Removal deletes the member and its devices.
update devices set last_bg_push_at = null, last_widget_push_at = null, bg_dirty = false, widget_dirty = false;
delete from devices where id = :'tablet';
select pg_temp.upload(:'log',:'peer',:'partner','bottle');
select pg_temp.publish(:'log',:'peer',:'partner',60);
select set_eq('select * from pg_temp.sweep()', pg_temp.each(:'phone'), 'a signed-out device gets nothing; the account''s other device still does');
delete from members where log_id = :'log' and user_id = :'peer';
select pg_temp.wait('2 hours');
select pg_temp.upload(:'log',:'owner',:'phone','bottle');
select pg_temp.publish(:'log',:'owner',:'phone',70);
select is_empty('select * from pg_temp.sweep()', 'removed devices get nothing');
select is_empty('select from push_jobs where not planned', 'no entry leaves a job to plan');

-- Requests stay uncommitted here: nothing reaches the network.
insert into devices(id,log_id,user_id,apns_token,widget_token) values (:'tablet',:'log',:'owner','a2','b2');
select vault.create_secret('https://aaaaaaaaaaaaaaaaaaaa.supabase.co','project_url');
select vault.create_secret('synthetic-hook','push_hook_secret');
select pg_temp.upload(:'log',:'owner',:'phone','bottle');
select is((select count(*) from net.http_request_queue where convert_from(body,'UTF8')::jsonb = '{"sweep":"dirty"}'),
  1::bigint, 'an entry wakes the sweep at once');
select push_private.sweep();
select is((select count(*) from net.http_request_queue where convert_from(body,'UTF8')::jsonb = '{"sweep":"dirty"}'),
  2::bigint, 'the minute sweep retries a mark nobody took');
select pg_temp.sweep();
select pg_temp.upload(:'log',:'owner',:'phone','bottle');
select is((select count(*) from net.http_request_queue where convert_from(body,'UTF8')::jsonb = '{"sweep":"dirty"}'),
  3::bigint, 'every entry wakes the sweep');
select is_empty('select * from pg_temp.sweep()', 'a change inside the gap sends nothing yet');
select ok((select bg_dirty from devices where id = :'tablet'), 'and waits for the minute sweep');

-- Marks are private, short-lived and never outlast what they announce.
select is_empty('select from push_private.marks where taken_by is null or skip_pair is not null', 'a sweep takes every mark and forgets the writer');
savepoint failed_upload;
select pg_temp.upload(:'log',:'owner',:'phone','bottle');
select is((select count(*) from push_private.marks where taken_by is null), 1::bigint, 'one batch leaves one mark');
rollback to failed_upload;
select is_empty('select from push_private.marks where taken_by is null', 'a rolled-back upload leaves none');
delete from devices where id <> :'phone';
select pg_temp.upload(:'log',:'owner',:'phone','bottle');
select is_empty('select * from pg_temp.sweep()', 'no recipients, no push');
select is_empty('select from push_private.marks where taken_by is null', 'and no mark left behind');
delete from push_jobs;
select is_empty('select from push_private.marks', 'marks go with their job');
select ok(not has_table_privilege(who, 'push_private.marks', 'select, insert, update, delete'), who || ' cannot touch marks')
  from unnest(array['anon','authenticated','service_role']) who;

insert into members(log_id,user_id,caregiver_id,display_name,role,status)
  values (:'log',:'peer',:'pcg','B','member','active');
insert into devices(id,log_id,user_id,apns_token,widget_token,pts_token)
  values (:'partner',:'log',:'peer','a3','b3','c3');
select gen_random_uuid() as running_start, floor(extract(epoch from now()) * 1000)::bigint as start_ms \gset
select pg_temp.sign_in(:'owner',:'phone');
set local role authenticated;
insert into events(log_id,line) values (:'log', jsonb_build_object('v',2,'id',:'running_start',
  'by',:'cg','at',:start_ms,'hlc',jsonb_build_array(:start_ms,0),'type','nursingStart','side','left')::text);
select put_summary(:'log', jsonb_build_object('nursing_since_ms',:start_ms,'nursing_by',:'cg'), :start_ms, 0);
reset role;
select push_dirty();
select set_eq(format('select concat_ws('' '', kind, device_id)
  from push_deliveries join push_jobs using (event_id) where log_id=%L', :'log'),
  pg_temp.each(:'partner'), 'a running start sends only background and widget pushes, even with a timer token');
select is_empty(format('select from push_jobs where log_id=%L and source_event_id=%L', :'log', :'running_start'),
  'a running start queues no event job for later timer delivery');
select * from finish();
rollback;
