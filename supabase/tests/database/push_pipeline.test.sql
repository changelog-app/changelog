begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select ok(not has_function_privilege('anon', rpc, 'execute')
      and not has_function_privilege('authenticated', rpc, 'execute')
      and has_function_privilege('service_role', rpc, 'execute'), 'service only: ' || rpc)
from unnest(array['push_had_widget_edit(uuid,uuid)', 'reserve_bg_slot(uuid,boolean)', 'push_pending()', 'push_dirty()', 'push_lease(uuid)',
                  'push_plan(uuid,uuid,boolean,boolean)', 'push_claim(uuid,uuid)',
                  'push_validate(bigint,uuid)', 'push_finish(bigint,uuid,integer,text)']) rpc;
select ok(not has_schema_privilege('anon','push_private','usage')
  and not has_schema_privilege('authenticated','push_private','usage'), 'hook helpers inaccessible');
select ok(not has_function_privilege('anon','register_push_device(uuid,uuid,text,uuid)','execute'),
          'registration requires authentication');
select is(push_private.signature('synthetic-hook',1800000000,'sweep:pending'),
          '8875c20c432a921329ead7010f5953d9ec080b1a4ec93b91fad068f7e43888a6',
          'hook signature matches shared worker vector');

\set owner '00000000-0000-4000-8000-000000000001'
\set peer  '00000000-0000-4000-8000-000000000002'
\set log   '10000000-0000-4000-8000-000000000001'
\set other '10000000-0000-4000-8000-000000000002'
\set job   '20000000-0000-4000-8000-000000000001'
\set next  '20000000-0000-4000-8000-000000000002'
\set phone '30000000-0000-4000-8000-000000000001'
\set cg    '40000000-0000-4000-8000-000000000001'
\set pcg   '40000000-0000-4000-8000-000000000002'
insert into auth.users(id) values (:'owner'),(:'peer');
insert into logs(id,owner_id,practice) values (:'log',:'owner',true),(:'other',:'owner',false);
insert into members(log_id,user_id,caregiver_id,display_name,role,status)
values (:'log',:'owner',:'cg','A','owner','active'),(:'log',:'peer',:'pcg','B','member','active'),
       (:'other',:'owner',:'cg','A','owner','active');
insert into devices(id,log_id,user_id,apns_token,widget_token)
  values (gen_random_uuid(),:'log',:'owner','a0','author-widget');
select json_build_object('sub', :'peer', 'role', 'authenticated')::text as peer_claims,
       json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims \gset
set local role authenticated;
set local request.jwt.claims to :'peer_claims';
select ok(not has_function_privilege('anon','register_timer_token(uuid,uuid,uuid,text,uuid)','execute'),
          'timer registration requires authentication');
select register_timer_token(:'phone',:'log',:'pcg','b0');
select register_timer_token(:'phone',:'log',:'pcg','b1',:'job');
select register_timer_token(:'phone',:'log',:'pcg','b2',:'job');
select is((select pts_token from devices where id = :'phone'),'b0','activity rotation preserves push-to-start');
select is((select token from activity_tokens where device_id = :'phone' and session_id = :'job'),
          'b2','session token rotates before background token registration');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'log','a1',:'cg'),
                 '42501', null, 'registration rejects a stale caregiver binding');
select register_push_device(:'phone',:'log','a1',:'pcg');
select register_push_device(:'phone',:'log','a2',:'pcg');
update devices set widget_token = 'widget-one' where id = :'phone';
set local request.jwt.claims to :'owner_claims';
select throws_ok(format('select register_timer_token(%L,%L,%L,%L)', :'phone',:'log',:'cg','ba'),
                 '42501', null, 'timer registration cannot overwrite a peer device');
select throws_ok(format('select register_timer_token(%L,%L,%L,%L,%L)', :'phone',:'other',:'cg','ba',:'job'),
                 '42501', null, 'timer registration cannot move a peer device into a real log');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'log','aa',:'cg'),
                 '42501', null, 'registration cannot take over peer device');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'other','aa',:'cg'),
                 '42501', null, 'registration cannot move a peer device into a real log');
select jsonb_build_object('v',2,'id',:'job','by',:'cg','at',1,'hlc','[1,0]'::jsonb,'type','bottle')::text as line \gset
insert into events(log_id,line) values (:'log', :'line');
insert into events(log_id,line) values (:'other', (:'line'::jsonb ||
  jsonb_build_object('type','pumpStart','at',floor(extract(epoch from now())*1000)::bigint))::text);
insert into events(log_id,line) values (:'log', (:'line'::jsonb || jsonb_build_object('id',:'next'))::text);
reset role;
select is((select count(*) from push_jobs where log_id = :'log' and source_event_id = :'job'), 1::bigint,
          'insert creates exactly one durable source job without a working hook');
select event_id as other_job from push_jobs where log_id = :'other' and source_event_id = :'job' \gset
select isnt(:'other_job'::uuid, :'job'::uuid, 'same source UUID in another log gets independent job');
select is(((push_lease(:'other_job')->>'line')::jsonb)->>'type','pumpStart','lease reads source only in its own log');
select push_lease(:'job')->>'lease' as lease \gset
select is(push_lease(:'job'),null,'duplicate hook cannot acquire current lease');
select push_plan(:'job',:'lease',false,true);
select push_plan(:'job',:'lease',false,true);
select results_eq(format('select device_id,kind from push_deliveries where event_id=%L order by kind',:'job'),
  format('values (%L::uuid,%L::text),(%L::uuid,%L::text)',:'phone','background',:'phone','widget'),
  'replay plans each destination once and excludes author');
select ok(not (select bg_dirty from devices where id = :'phone'), 'replay does not consume second slot');
select push_lease(:'next')->>'lease' as next_lease \gset
select push_plan(:'next',:'next_lease',false,true);
select is_empty(format('select from push_deliveries where event_id=%L',:'next'), 'neighboring job cannot reserve either slot twice');
select ok((select bg_dirty from devices where id = :'phone'), 'suppressed background work becomes dirty');
select ok((select widget_dirty from devices where id = :'phone'), 'suppressed widget work becomes dirty');
select ok(not exists(select from devices where user_id=:'owner' and widget_dirty), 'author gets no dirty wake');
select is_empty('select * from push_dirty()', 'dirty sweep observes same throttle');

select push_claim(:'job',:'lease')->>'id' as bg \gset
select is(push_validate(:'bg',:'lease'), 'a2', 'claimed background uses current matching token');
select push_finish(:'bg',:'lease',503,'ServiceUnavailable');
select push_claim(:'job',:'lease')->>'id' as widget \gset
select is(push_validate(:'widget',:'lease'),'widget-one','next claim skips retry on same lease');
update devices set widget_token='widget-two' where id=:'phone';
select push_finish(:'widget',:'lease',410,'Unregistered');
select is((select widget_token from devices where id=:'phone'),'widget-two','late failure preserves rotated token');
select is(push_claim(:'job',:'lease'),null,'same lease cannot retry explicit rejection');
update push_jobs set lease_until=now() - interval '1 second' where event_id=:'job';
select push_lease(:'job')->>'lease' as retry \gset
select is(push_claim(:'job',:'retry')->>'id', :'bg', 'later lease retries explicitly rejected delivery');
select is(push_validate(:'bg',:'lease'),null,'old lease cannot send retry');
select push_finish(:'bg',:'lease',200,null);
select is((select state from push_deliveries where id=:'bg'),'sending','stale lease cannot finalize retry');
select push_finish(:'bg',:'retry',400,'BadDeviceToken');
select is((select apns_token from devices where id=:'phone'), null,'definitive token rejection clears only matching token');
select is(push_claim(:'job',:'retry'),null,'no pending deliveries remain');
select is((select state from push_jobs where event_id=:'job'),'done','job finalized after last terminal delivery');

update devices set apns_token='a3', last_bg_push_at=now()-interval '21 minutes', bg_dirty=true where id=:'phone';
select push_dirty() as dirty \gset
select is_empty('select from push_dirty()', 'second concurrent-sweep equivalent finds slot already consumed');
select push_lease(:'dirty')->>'lease' as dirty_lease \gset
select push_claim(:'dirty',:'dirty_lease')->>'id' as dirty_id \gset
update members set status='pending' where log_id=:'log' and user_id=:'peer';
select is(push_validate(:'dirty_id',:'dirty_lease'),null,'revocation between planning and sending prevents dirty wake');
select is((select state from push_deliveries where id=:'dirty_id'),'dropped','ineligible destination becomes terminal');

update members set status='active' where log_id=:'log' and user_id=:'peer';
select gen_random_uuid() as forced \gset
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',:'forced','type','nursingStart'))::text);
select push_lease(:'forced')->>'lease' as flease \gset
select push_plan(:'forced',:'flease',true,true);
select push_claim(:'forced',:'flease')->>'id' as lost \gset
update push_jobs set lease_until=now()-interval '1 second' where event_id=:'forced';
select push_lease(:'forced')->>'lease' as recovery \gset
select is((select state from push_deliveries where id=:'lost'),'unknown','crash after claim is not safe to retry');
select is(push_claim(:'forced',:'recovery')->>'kind','widget','reclaimed lease sends only untouched delivery');
update push_jobs set created_at=now()-interval '10 minutes' where event_id=:'forced';
select is(push_lease(:'forced'),null,'expired work cannot be leased');
select is((select state from push_jobs where event_id=:'forced'),'dropped','expiry closes job');
select ok(not exists(select from push_deliveries where event_id=:'forced' and state<>'unknown'),
          'in-flight work stays unknown at expiry');

-- A remote insert can wake WidgetKit before the app publishes its projection.
select ok((select widget_dirty from devices where id=:'phone'), 'immediate wake before projection retains catch-up');
update devices set last_widget_push_at=now()-interval '20 minutes' where id=:'phone';
select is_empty('select from push_dirty()', 'no dirty wake while projection is missing');
insert into summary(log_id,last_feed_at_ms,hlc_w,hlc_c,updated_at)
  values (:'log',1,1,0,now()-interval '1 minute');
select is_empty('select from push_dirty()', 'stale projection cannot consume dirty wake');
update summary set updated_at=now() where log_id=:'log';

-- net requests stay uncommitted in this test: nothing reaches the network.
select vault.create_secret('https://aaaaaaaaaaaaaaaaaaaa.supabase.co','project_url');
select vault.create_secret('synthetic-hook','push_hook_secret');
select push_private.sweep();
select ok(exists(select from net.http_request_queue where convert_from(body,'UTF8')::jsonb='{"sweep":"dirty"}'
    and headers->>'x-hook-secret' = push_private.signature('synthetic-hook',
    (headers->>'x-hook-expiry')::bigint,'sweep:dirty')), 'widget alone schedules signed dirty sweep');
select push_dirty() as widget_job \gset
select is_empty('select from push_dirty()', 'widget-only catch-up consumes one slot');
select push_lease(:'widget_job')->>'lease' as widget_lease \gset
select push_claim(:'widget_job',:'widget_lease')->>'id' as widget_id \gset
select is((select kind from push_deliveries where id=:'widget_id'), 'widget', 'catch-up needs no background delivery');
update devices set widget_token='c1' where id=:'phone';
select is(push_validate(:'widget_id',:'widget_lease'),null,'rotation invalidates queued widget recipient before send');

select gen_random_uuid() as pump \gset
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',:'pump','type','pumpStop'))::text);
select push_lease(:'pump')->>'lease' as pump_lease \gset
select push_plan(:'pump',:'pump_lease',true,false);
select ok(not (select widget_dirty from devices where id=:'phone')
  and not exists(select from push_deliveries where event_id=:'pump' and kind='widget'),
  'pump boundary grants no widget slot or dirty catch-up');

select gen_random_uuid() as boundary \gset
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',:'boundary','type','nursingStop'))::text);
select push_lease(:'boundary')->>'lease' as boundary_lease \gset
select push_plan(:'boundary',:'boundary_lease',true,true);
select push_claim(:'boundary',:'boundary_lease');
select push_claim(:'boundary',:'boundary_lease')->>'id' as rejected \gset
select is(push_validate(:'rejected',:'boundary_lease'),'c1','nursing boundary bypasses widget wait');
update devices set widget_dirty=true where id=:'phone';
select push_finish(:'rejected',:'boundary_lease',400,'BadDeviceToken');
select ok((select widget_token is null and not widget_dirty and apns_token='a3' from devices where id=:'phone'),
          'definitive widget rejection clears only widget token and queued catch-up');

select gen_random_uuid() as note \gset
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',:'note','type','note'))::text);
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',gen_random_uuid(),
    'type','correction','entry',upper(:'note'),'replacement',jsonb_build_object('kind','bottle')))::text);
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',gen_random_uuid(),
    'type','correction','entry',:'note','replacement',null))::text);
select ok(push_had_widget_edit(:'log',:'note'),'removed note-to-bottle revision still affects widget');
select ok(not push_had_widget_edit(:'other',:'note'),'correction in another log cannot affect widget');

select push_private.wake('{"sweep":"pending"}');
select ok(exists(select from net.http_request_queue where
    headers->>'x-hook-secret' = push_private.signature('synthetic-hook',
    (headers->>'x-hook-expiry')::bigint,'sweep:pending')
    and (headers->>'x-hook-expiry')::bigint between floor(extract(epoch from clock_timestamp()))::bigint + 58
                                              and floor(extract(epoch from clock_timestamp()))::bigint + 60
    and headers::text not like '%synthetic-hook%' and timeout_milliseconds=15000
    and url='https://aaaaaaaaaaaaaaaaaaaa.supabase.co/functions/v1/push'
    and convert_from(body,'UTF8')::jsonb='{"sweep":"pending"}'),
    'queued request binds action and expiry without exposing Vault key');
create or replace function push_private.signature(secret text, expiry bigint, action text) returns text
language plpgsql immutable strict set search_path = '' as $$
begin raise exception 'Synthetic hook failure'; end;
$$;
select gen_random_uuid() as fault \gset
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',:'fault'))::text);
select is((select count(*) from push_jobs where event_id=:'fault'),1::bigint,'hook exception does not abort insert or lose durable job');
select * from finish();
rollback;
