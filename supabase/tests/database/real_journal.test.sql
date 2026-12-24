begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as peer, gen_random_uuid() as log,
       gen_random_uuid() as cg, gen_random_uuid() as pcg, gen_random_uuid() as former,
       gen_random_uuid() as phone, gen_random_uuid() as old, gen_random_uuid() as boundary,
       gen_random_uuid() as root, floor(extract(epoch from now()) * 1000)::bigint as ms \gset
insert into auth.users(id) values (:'owner'), (:'peer');
insert into logs(id,owner_id,practice) values (:'log',:'owner',false);
insert into members(log_id,user_id,caregiver_id,display_name,role,status) values
  (:'log',:'owner',:'cg','A','owner','active'), (:'log',:'peer',:'former','B','member','active');
update members set caregiver_id = :'pcg' where user_id = :'peer' and log_id = :'log';
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'peer', 'role', 'authenticated')::text as peer_claims,
       jsonb_build_object('v',2,'type','nursingStart','id',:'root','at',:ms,'by',null,
                          'hlc',jsonb_build_array(:ms,0))::text as line \gset

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select register_push_device(:'phone',:'log',null,:'cg');
select register_timer_token(:'phone',:'log',:'cg','ab');
set local request.jwt.claims to :'peer_claims';
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
  ((:'line'::jsonb - 'by') || patch)::text), '42501', null, label)
from (values (jsonb_build_object('by',:'former'), 'former enrollment rejected'),
             (jsonb_build_object('by',:'cg'), 'another active caregiver rejected'),
             ('{}'::jsonb, 'missing author is not explicit null')) t(patch,label);
insert into events(log_id,line) values
  (:'log', (:'line'::jsonb || jsonb_build_object('type','bottle','id',:'old','at',:ms-86400001))::text),
  (:'log', (:'line'::jsonb || jsonb_build_object('type','bottle','id',:'boundary','at',:ms-86400000,'by',:'pcg'))::text),
  (:'log', :'line');
select ok((select by_caregiver is null and created_by = :'peer' and line = :'line'
           from events where log_id = :'log' and id = :'root'), 'null author preserves line and authenticated uploader');
select is((select by_caregiver from events where log_id = :'log' and id = :'boundary'),
          :'pcg'::uuid, 'current caregiver accepted');
select ok(exists(select from events where log_id = :'log' and id = :'old'), 'old history still syncs');
reset role;
select push_dirty();
update devices set apns_token='ab' where id = :'phone';
set local role authenticated;
insert into events(log_id,line) values
  (:'log', (:'line'::jsonb || jsonb_build_object('type','bottle','id',gen_random_uuid(),'at',:ms-86400001))::text);
reset role;
select is_empty('select from push_private.marks where taken_by is null', 'history older than 24 hours marks nothing');
set local role authenticated;
insert into events(log_id,line) values
  (:'log', (:'line'::jsonb || jsonb_build_object('type','bottle','id',gen_random_uuid(),'at',:ms-86400000))::text);
reset role;
select is((select count(*) from push_private.marks where taken_by is null and bg), 1::bigint, 'exactly 24 hours old still counts, regardless of HLC');
select push_dirty();
select results_eq('select device_id from push_deliveries where kind=''background''', array[:'phone'::uuid], 'boundary reaches real-log device');

update devices set apns_token=null where id = :'phone';
insert into push_jobs(event_id,log_id,source_event_id) values (:'root',:'log',:'root');
select push_lease(:'root')->>'lease' as lease \gset
select push_activity_plan(:'root',:'lease',true,true,:'root',1,:ms,null,null,null);
select push_claim(:'root',:'lease')->>'id' as delivery \gset
select push_activity_finish(:'delivery',:'lease',201,null,'channel');
select push_claim(:'root',:'lease')->>'id' as start_delivery \gset
select push_activity_validate(:'start_delivery',:'lease') as destination \gset
select is(:'destination'::jsonb->>'token','ab','real timer targets partner push-to-start token');
select ok((:'destination'::jsonb->>'by')::uuid not in (:'peer',:'owner',:'root'),
          'unattributed start carries a shared timer marker, never an account or private marker');

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select end_sharing(:'log',false);
select throws_ok(format('select register_push_device(%L,%L,%L,%L)', :'phone',:'log','ab',:'cg'),
                 '42501', null, 'inactive owner cannot register push');
select throws_ok(format('select register_timer_token(%L,%L,%L,%L)', :'phone',:'log',:'cg','ab'),
                 '42501', null, 'inactive owner cannot register timer');
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        (:'line'::jsonb || jsonb_build_object('id',gen_random_uuid()))::text),
                 '42501', null, 'null author cannot bypass inactive membership');
reset role;
select is(push_activity_validate(:'start_delivery',:'lease'),null,'end revokes queued real timer delivery');
select * from finish();
rollback;
