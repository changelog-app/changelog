begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as guest, gen_random_uuid() as stranger,
       gen_random_uuid() as phone, gen_random_uuid() as owner_key, gen_random_uuid() as guest_key \gset
insert into auth.users(id) values (:'owner'), (:'guest'), (:'stranger');
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest', :'stranger');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims,
       json_build_object('sub', :'stranger', 'role', 'authenticated')::text as stranger_claims \gset

select ok(not has_function_privilege('anon', 'end_sharing(uuid,boolean)', 'execute'), 'no anonymous end');
set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', :'owner_key', true) as log \gset
select create_invite(:'log', true)->>'code' as first, create_invite(:'log', true)->>'code' as spare \gset
select throws_ok(format('select end_sharing(%L,false)', :'log'), '42501', null, 'wrong practice scope');
set local request.jwt.claims to :'stranger_claims';
select throws_ok(format('select end_sharing(%L,true)', :'log'), '42501', null, 'stranger cannot end');
set local request.jwt.claims to :'guest_claims';
select accept_invite(:'first', 'Guest', :'guest_key', true);
select throws_ok(format('select end_sharing(%L,true)', :'log'), '42501', null, 'member cannot end');
select caregiver_id as guest_id from members where log_id = :'log' and user_id = :'guest' \gset
select register_push_device(:'phone', :'log', 'ab', :'guest_id');
select register_widget_key(:'phone', sha256('guest'::bytea));
select put_summary(:'log', '{"last_feed_at_ms":100}', 100, 1);
select format('{"v":2,"id":"%s","type":"bottle","at":100,"by":"%s","hlc":[101,3]}',
              gen_random_uuid(), :'guest_id') as line \gset
insert into events(log_id,line) values (:'log', :'line');
reset role;
select ok(exists(select from push_private.dirty_slots where id = :'phone'), 'device eligible before end');
select ok(exists(select from read_widget_summary(sha256('guest'::bytea))), 'widget reads before end');

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select end_sharing(:'log', true) as ended \gset
select is(end_sharing(:'log', true), :'ended'::timestamptz, 'retry returns original end time');
select is(membership_status(:'log', true), 'removed', 'owner stops syncing');
select is_empty(format('select * from membership_for_caregiver(%L,true)', :'owner_key'), 'owner binding retired');
select is_empty(format('select from events where log_id = %L', :'log'), 'no owner event reads');
select throws_ok(format('select put_summary(%L,''{}'',102,1)', :'log'), '42501', null, 'no owner summary writes');
select throws_ok(format('select create_invite(%L,true)', :'log'), '22023', null, 'no new invites');
select throws_ok(format('select approve_member(%L,%L)', :'log', :'guest'), '22023', null, 'no legacy approval');
select is(invite_member_name(:'spare', true), null, 'no name preview');
set local request.jwt.claims to :'guest_claims';
select is(membership_status(:'log', true), 'removed', 'member stops syncing');
select is_empty(format('select * from membership_for_caregiver(%L,true)', :'guest_key'), 'guest binding retired');
select is_empty(format('select from logs where id = %L', :'log'), 'member cannot read log');
select is_empty(format('select from events where log_id = %L', :'log'), 'no member event reads');
select is_empty(format('select from summary where log_id = %L', :'log'), 'no member summary reads');
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        (:'line'::jsonb || jsonb_build_object('id', gen_random_uuid()))::text),
                 '42501', null, 'no member event writes');
select throws_ok(format('update members set status = ''active'' where log_id = %L', :'log'),
                 '42501', null, 'member cannot restore status');
select throws_ok(format('select accept_invite(%L,null,gen_random_uuid(),true)', :'spare'),
                 '22023', null, 'no extra device');
set local request.jwt.claims to :'stranger_claims';
select throws_ok(format('select accept_invite(%L,''New'',gen_random_uuid(),true)', :'spare'),
                 '22023', null, 'no new member');
reset role;
select is((select ended_at from logs where id = :'log'), :'ended'::timestamptz, 'ended log retained');
select is((select line from events where log_id = :'log'), :'line', 'event retained intact');
select ok(not exists(select from push_private.dirty_slots where id = :'phone'), 'no push eligibility');
select ok(not exists(select from read_widget_summary(sha256('guest'::bytea))), 'no widget reads');

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', :'owner_key', true) as fresh \gset
select isnt(:'fresh'::uuid, :'log'::uuid, 'owner can restart from the same journal');
select create_invite(:'fresh', true)->>'code' as fresh_code \gset
set local request.jwt.claims to :'guest_claims';
select is(accept_invite(:'fresh_code', 'Guest', :'guest_key', true), :'fresh'::uuid, 'guest can join fresh log');
set local request.jwt.claims to :'owner_claims';
select results_eq(format('delete from logs where id = %L and owner_id = %L and practice returning id',
                         :'log', :'owner'), format('select %L::uuid', :'log'), 'owner can still delete');
reset role;
select ok(not exists(select from logs where id = :'log'), 'explicit deletion removes log');
select ok(not exists(select from events where log_id = :'log'), 'explicit deletion cascades to events');
select * from finish();
rollback;
