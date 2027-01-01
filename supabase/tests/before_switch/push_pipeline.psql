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
\set entry '20000000-0000-4000-8000-000000000001'
\set next  '20000000-0000-4000-8000-000000000002'
\set phone '30000000-0000-4000-8000-000000000001'
\set cg    '40000000-0000-4000-8000-000000000001'
\set pcg   '40000000-0000-4000-8000-000000000002'
\set mine  '30000000-0000-4000-8000-000000000002'
insert into auth.users(id) values (:'owner'),(:'peer');
insert into logs(id,owner_id,practice) values (:'log',:'owner',true),(:'other',:'owner',false);
insert into members(log_id,user_id,caregiver_id,display_name,role,status)
values (:'log',:'owner',:'cg','A','owner','active'),(:'log',:'peer',:'pcg','B','member','active'),
       (:'other',:'owner',:'cg','A','owner','active');
insert into devices(id,log_id,user_id,apns_token,widget_token)
  values (:'mine',:'log',:'owner','a0','author-widget');
select json_build_object('sub', :'peer', 'role', 'authenticated')::text as peer_claims,
       json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims \gset
set local role authenticated;
set local request.jwt.claims to :'peer_claims';
select ok(not has_function_privilege('anon','register_timer_token(uuid,uuid,uuid,text,uuid)','execute'),
          'timer registration requires authentication');
select register_timer_token(:'phone',:'log',:'pcg','b0');
select register_timer_token(:'phone',:'log',:'pcg','b1',:'entry');
select register_timer_token(:'phone',:'log',:'pcg','b2',:'entry');
select is((select pts_token from devices where id = :'phone'),'b0','activity rotation preserves push-to-start');
select is((select token from activity_tokens where device_id = :'phone' and session_id = :'entry'),
          'b2','session token rotates before background token registration');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'log','a1',:'cg'),
                 '42501', null, 'registration rejects a stale caregiver binding');
select register_push_device(:'phone',:'log','a1',:'pcg');
select register_push_device(:'phone',:'log','a2',:'pcg');
update devices set widget_token = 'widget-one' where id = :'phone';
set local request.jwt.claims to :'owner_claims';
select throws_ok(format('select register_timer_token(%L,%L,%L,%L)', :'phone',:'log',:'cg','ba'),
                 '42501', null, 'timer registration cannot overwrite a peer device');
select throws_ok(format('select register_timer_token(%L,%L,%L,%L,%L)', :'phone',:'other',:'cg','ba',:'entry'),
                 '42501', null, 'timer registration cannot move a peer device into a real log');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'log','aa',:'cg'),
                 '42501', null, 'registration cannot take over peer device');
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'other','aa',:'cg'),
                 '42501', null, 'registration cannot move a peer device into a real log');
select jsonb_build_object('v',2,'id',:'entry','by',:'cg','at',1,'hlc','[1,0]'::jsonb,'type','bottle')::text as line \gset
select json_build_object('x-device-id', :'mine')::text as mine_header \gset
set local request.headers to :'mine_header';
insert into events(log_id,line) values (:'log', :'line');
insert into events(log_id,line) values (:'log', (:'line'::jsonb || jsonb_build_object('id',:'next'))::text);
select put_summary(:'log','{"last_feed_at_ms":1}',1,0);
reset role;
select is_empty('select from push_jobs','an entry marks devices and creates no job, even without a working hook');
select results_eq('select bg, count(*) from push_private.marks where taken_by is null group by bg order by bg',
  'values (false, 1::bigint), (true, 2::bigint)', 'two entries and a summary each leave a waiting mark');
select push_dirty() as job \gset
select is_empty(format('select from devices where id = %L and (bg_dirty or widget_dirty)', :'mine'), 'only the other device is marked');
select is_empty('select * from push_dirty()', 'a second sweep finds nothing left to send');
select results_eq(format('select device_id,kind from push_deliveries where event_id=%L order by kind',:'job'),
  format('values (%L::uuid,%L::text),(%L::uuid,%L::text)',:'phone','background',:'phone','widget'),
  'two entries and their summary are one push of each kind');
select push_lease(:'job')->>'lease' as lease \gset
select is(push_lease(:'job'),null,'duplicate hook cannot acquire current lease');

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
update devices set last_bg_push_at=null, last_widget_push_at=null, bg_dirty=true, widget_dirty=true where id=:'phone';
select push_dirty() as crashed \gset
select push_lease(:'crashed')->>'lease' as flease \gset
select push_claim(:'crashed',:'flease')->>'id' as lost \gset
update push_jobs set lease_until=now()-interval '1 second' where event_id=:'crashed';
select push_lease(:'crashed')->>'lease' as recovery \gset
select is((select state from push_deliveries where id=:'lost'),'unknown','crash after claim is not safe to retry');
select is(push_claim(:'crashed',:'recovery')->>'kind','widget','reclaimed lease sends only untouched delivery');
update push_jobs set created_at=now()-interval '10 minutes' where event_id=:'crashed';
select is(push_lease(:'crashed'),null,'expired work cannot be leased');
select is((select state from push_jobs where event_id=:'crashed'),'dropped','expiry closes job');
select ok(not exists(select from push_deliveries where event_id=:'crashed' and state<>'unknown'),
          'in-flight work stays unknown at expiry');

update devices set last_widget_push_at=now()-interval '30 seconds', widget_dirty=true where id=:'phone';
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

update devices set last_widget_push_at=null, widget_dirty=true where id=:'phone';
select push_dirty() as rejection \gset
select push_lease(:'rejection')->>'lease' as rejection_lease \gset
select push_claim(:'rejection',:'rejection_lease')->>'id' as rejected \gset
select is(push_validate(:'rejected',:'rejection_lease'),'c1','sweep uses the current widget token');
update devices set widget_dirty=true where id=:'phone';
select push_finish(:'rejected',:'rejection_lease',400,'BadDeviceToken');
select ok((select widget_token is null and not widget_dirty and apns_token='a3' from devices where id=:'phone'),
          'definitive widget rejection clears only widget token and queued catch-up');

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
update devices set last_bg_push_at=null, bg_dirty=false where id=:'phone';
insert into events(log_id,line) values (:'log',(:'line'::jsonb || jsonb_build_object('id',:'fault'))::text);
select ok(exists(select from events where id=:'fault')
  and exists(select from push_private.marks where log_id=:'log' and bg and taken_by is null),
  'hook exception does not abort the entry or lose its mark');
select * from finish();
rollback;
