begin;
\ir ../encrypted_log.psql
-- Nothing starts on another phone since 20261224033000. Until the cleanup the functions stay, `push` still calls the last
-- three, and the sweep deletes channels from before. They plan from readable entries, so here the table takes some.
alter table events disable trigger closed;

select ok(not has_function_privilege('authenticated',rpc,'execute') and
  not has_function_privilege('anon',rpc,'execute') and has_function_privilege('service_role',rpc,'execute'),
  'service role only: ' || rpc)
from unnest(array['push_activity_plan(uuid,uuid,boolean,boolean,uuid,integer,bigint,bigint,uuid,bigint)',
  'push_activity_history(uuid,uuid)','push_activity_validate(bigint,uuid)',
  'push_activity_finish(bigint,uuid,integer,text,text)','push_channels()']) rpc;

select gen_random_uuid() as owner,gen_random_uuid() as peer,gen_random_uuid() as lg,
  gen_random_uuid() as a,gen_random_uuid() as b,gen_random_uuid() as cg,gen_random_uuid() as pcg,
  gen_random_uuid() as root,gen_random_uuid() as edit,gen_random_uuid() as stop,gen_random_uuid() as undo,
  gen_random_uuid() as removal \gset
insert into auth.users(id) values (:'owner'),(:'peer');
insert into logs(id,owner_id,key_check) values (:'lg',:'owner',sha256('key'));
insert into members(log_id,user_id,caregiver_id,display_name,name_box,role,status)
  values (:'lg',:'owner',:'cg','-',pg_temp.box(285),'owner','active'),(:'lg',:'peer',:'pcg','-',pg_temp.box(285),'member','active');
insert into devices(id,log_id,user_id,pts_token) values (:'a',:'lg',:'owner','a0'),(:'b',:'lg',:'peer','b0');
insert into activity_tokens values (:'a',:'root','a1');
create function pg_temp.append(p_log uuid,p_user uuid,p_id uuid,p_type text,fields jsonb default '{}')
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',jsonb_build_object('sub',p_user,'role','authenticated')::text,true);
  insert into events(log_id,line,created_by) select p_log,(jsonb_build_object('v',2,'id',p_id,
    'by',m.caregiver_id,'at',1000,'hlc','[1000,0]'::jsonb,'type',p_type) || fields)::text,p_user
    from members m where m.log_id=p_log and m.user_id=p_user;
  insert into push_jobs(event_id,log_id,source_event_id) values (p_id,p_log,p_id);
end;
$$;
select pg_temp.append(:'lg',:'owner',:'root','nursingStart');
select push_lease(:'root')->>'lease' as lease \gset
select throws_ok(format('select push_activity_plan(%L,%L,true,true,%L,0,1000,null,null,null)',:'root',:'lease',:'root'),
  '40001',null,'stale projection cannot overwrite a newer transition');
select push_activity_plan(:'root',:'lease',true,true,:'root',1,1000,null,null,null);
select push_activity_plan(:'root',:'lease',true,true,:'root',1,1000,null,null,null);
select is((select count(*) from push_deliveries where event_id=:'root'),1::bigint,'create planned once, no starts before channel exists');
select push_claim(:'root',:'lease')->>'id' as delivery \gset
select ok(push_activity_validate(:'delivery',:'lease') is not null,'current open generation may create channel');
select push_activity_finish(:'delivery',:'lease',201,null,'first');
select push_activity_finish(:'delivery',:'lease',201,null,'duplicate');
select is((select channel_id from la_sessions where start_id=:'root'),'first','ack installs channel once');
select results_eq(format('select device_id from push_deliveries where kind=%L','la_start'),
  format('values (%L::uuid)',:'b'),'PTS targets only partner');
select push_claim(:'root',:'lease')->>'id' as start_delivery \gset
select is(push_activity_validate(:'start_delivery',:'lease')->>'token','b0','start validates partner PTS token');
update devices set pts_token='b2' where id=:'b';
select push_activity_finish(:'start_delivery',:'lease',400,'BadDeviceToken',null);
select is((select pts_token from devices where id=:'b'),'b2','late rejection preserves rotated PTS token');

select pg_temp.append(:'lg',:'peer',:'edit','correction',jsonb_build_object('entry',upper(:'root'),
  'replacement',jsonb_build_object('kind','nursing','start',900)));
select push_lease(:'edit')->>'lease' as edit_lease \gset
select push_activity_plan(:'edit',:'edit_lease',false,true,:'root',2,900,null,null,null);
select push_activity_plan(:'edit',:'edit_lease',false,true,:'root',2,900,null,null,null);
select is((select count(*) from push_deliveries where event_id=:'edit' and kind='la_update'),2::bigint,
  'correction produces one broadcast and one starter push across replay');
select push_claim(:'edit',:'edit_lease')->>'id' as broadcast \gset
update members set status='pending' where log_id=:'lg' and user_id=:'peer';
select is(push_activity_validate(:'broadcast',:'edit_lease'),null,'broadcast suppressed after subscriber loses membership');
update members set status='active' where log_id=:'lg' and user_id=:'peer';
select push_claim(:'edit',:'edit_lease')->>'id' as direct \gset
select is(push_activity_validate(:'direct',:'edit_lease')->>'token','a1','corrected start sent to starter activity token');
select push_activity_finish(:'direct',:'edit_lease',410,'Unregistered',null);
select is_empty(format('select from activity_tokens where device_id=%L',:'a'),'permanent rejection clears exact starter token');
insert into activity_tokens values (:'a',:'root','a2');

select pg_temp.append(:'lg',:'owner',:'stop','nursingStop',jsonb_build_object('start',:'root'));
select push_lease(:'stop')->>'lease' as stop_lease \gset
select push_activity_plan(:'stop',:'stop_lease',true,true,:'root',3,900,1100,null,null);
select push_claim(:'stop',:'stop_lease')->>'id' as ending \gset
select is(push_activity_validate(:'ending',:'stop_lease')->>'end','1100','closed projection carries end time');
select pg_temp.append(:'lg',:'peer',:'undo','stopUndone',jsonb_build_object('stop',upper(:'stop')));
select is(jsonb_array_length(push_activity_history(:'lg',:'root')),4,'scoped projection includes indirect undo');
select push_lease(:'undo')->>'lease' as undo_lease \gset
select push_activity_plan(:'undo',:'undo_lease',true,true,:'root',4,900,null,:'undo',1100);
select is(push_activity_validate(:'ending',:'stop_lease')->>'channel','first','delayed end addresses retired channel, not reopened one');
select push_activity_finish(:'ending',:'stop_lease',200,null,null);
select push_claim(:'undo',:'undo_lease')->>'id' as reopen \gset
select push_activity_finish(:'reopen',:'undo_lease',201,null,'second');
select push_claim(:'undo',:'undo_lease')->>'id' as reopened \gset
select is(push_activity_validate(:'reopened',:'undo_lease')->>'token','a0','peer undo starts original author remotely');
select is(push_activity_validate(:'reopened',:'undo_lease')->>'by',:'cg','restart keeps original caregiver attribute');
select push_activity_finish(:'reopened',:'undo_lease',410,'Unregistered',null);
select is((select pts_token from devices where id=:'a'),null,'unregistered PTS token cleared');

select is_empty('select from push_channels()','recently ended generation retained');
update push_private.retired_channels set ended_at=now()-interval '12 hours 1 second';
select vault.create_secret('https://aaaaaaaaaaaaaaaaaaaa.supabase.co','project_url');
select vault.create_secret('synthetic-hook','push_hook_secret');
select push_private.sweep();
select ok(exists(select from net.http_request_queue where convert_from(body,'UTF8')::jsonb='{"sweep":"channels"}'
    and headers->>'x-hook-secret'=push_private.signature('synthetic-hook',
    (headers->>'x-hook-expiry')::bigint,'sweep:channels')), 'retired channel schedules cleanup after session reopens');
select push_channels() as cleanup \gset
select is_empty('select from push_channels()','second sweep cannot queue second deletion');
select push_lease(:'cleanup')->>'lease' as cleanup_lease \gset
select push_claim(:'cleanup',:'cleanup_lease')->>'id' as deletion \gset
select is(push_activity_validate(:'deletion',:'cleanup_lease')->>'channel','first','sweep deletes old channel after undo');
select push_activity_finish(:'deletion',:'cleanup_lease',null,null,null);
select is_empty('select from push_channels()','ambiguous cleanup backs off instead of looping');
update push_private.retired_channels set retry_after=now()-interval '1 minute';
select push_channels() as retried \gset
select push_lease(:'retried')->>'lease' as retry_lease \gset
select push_claim(:'retried',:'retry_lease')->>'id' as retry_id \gset
select is(push_activity_validate(:'retry_id',:'retry_lease')->>'channel','first','idempotent cleanup retries same retired channel');
select push_activity_finish(:'retry_id',:'retry_lease',400,'ChannelNotRegistered',null);
select ok((select channel_deleted_at is not null from push_private.retired_channels where channel_id='first')
  and (select channel_id='second' and channel_deleted_at is null from la_sessions where start_id=:'root'),
  'cleanup acknowledgement leaves current channel intact');

select pg_temp.append(:'lg',:'owner',:'removal','correction',jsonb_build_object('entry',:'root','replacement',null));
select push_lease(:'removal')->>'lease' as rm_lease \gset
select push_activity_plan(:'removal',:'rm_lease',false,true,:'root',5,null,null,null,null);
select push_claim(:'removal',:'rm_lease')->>'id' as removed \gset
select is(push_activity_validate(:'removed',:'rm_lease')->>'deleted','true','deleted projection requests immediate dismissal');
select gen_random_uuid() as restore \gset
update devices set apns_token='b3',last_bg_push_at=now() where id=:'b';
select pg_temp.append(:'lg',:'owner',:'restore','correction',jsonb_build_object('entry',:'root',
  'replacement',jsonb_build_object('kind','nursing','start',900),'observed',jsonb_build_array(:'removal')));
select push_lease(:'restore')->>'lease' as restore_lease \gset
select push_activity_plan(:'restore',:'restore_lease',false,true,:'root',6,900,null,:'restore',null);
select is((select starter_user from la_sessions where start_id=:'root'),:'owner'::uuid,'owner undo starts owner phone locally');
select ok(exists(select from push_deliveries where event_id=:'restore' and device_id=:'b' and kind='background'),
  'correction reopening a session bypasses partner background throttle');
select push_claim(:'restore',:'restore_lease')->>'id' as restore_bg \gset
select push_finish(:'restore_bg',:'restore_lease',200,null);
select push_claim(:'restore',:'restore_lease')->>'id' as restore_create \gset
select push_activity_finish(:'restore_create',:'restore_lease',201,null,'third');
select push_claim(:'restore',:'restore_lease')->>'id' as restore_start \gset
select push_activity_finish(:'restore_start',:'restore_lease',400,'BadDeviceToken',null);
select is((select pts_token from devices where id=:'b'),null,'bad PTS token cleared when it still matches');

select gen_random_uuid() as batch_stop,gen_random_uuid() as batch_undo \gset
select pg_temp.append(:'lg',:'owner',:'batch_stop','nursingStop',jsonb_build_object('start',:'root'));
select pg_temp.append(:'lg',:'peer',:'batch_undo','stopUndone',jsonb_build_object('stop',:'batch_stop'));
select push_lease(:'batch_stop')->>'lease' as bs_lease \gset
select push_lease(:'batch_undo')->>'lease' as bu_lease \gset
select push_activity_plan(:'batch_stop',:'bs_lease',true,true,:'root',8,900,null,:'batch_undo',1000);
select push_activity_plan(:'batch_undo',:'bu_lease',true,true,:'root',8,900,null,:'batch_undo',1000);
select ok((select starter_user=:'peer' and reopen_event=:'batch_undo' from la_sessions where start_id=:'root'),
  'batched stop and undo use actual undo author even when earlier stop job plans the transition');
select is((select count(*) from push_deliveries where event_id in (:'batch_stop',:'batch_undo') and kind='channel_create'),
  1::bigint,'batched undo creates one new generation');
select is((select count(*) from push_deliveries where event_id in (:'batch_stop',:'batch_undo')
  and kind='la_end' and device_id is null and la_end_ms=1000),1::bigint,'batched undo ends previous channel once');
select ok(exists(select from push_private.retired_channels where channel_id='third'),'batched undo retires previous channel');
select * from finish();
rollback;
