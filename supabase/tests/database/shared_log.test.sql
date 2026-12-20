begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

\set owner '00000000-0000-4000-8000-000000000001'
\set guest '00000000-0000-4000-8000-000000000002'
\set third '00000000-0000-4000-8000-000000000003'
\set owner_nonce '10000000-0000-4000-8000-000000000001'
\set guest_nonce '10000000-0000-4000-8000-000000000002'
\set third_cg '10000000-0000-4000-8000-000000000003'

insert into auth.users(id) values (:'owner'), (:'guest'), (:'third');
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest', :'third');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims,
       json_build_object('sub', :'third', 'role', 'authenticated')::text as third_claims \gset

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', :'owner_nonce', true) as log \gset
select is((select owner_id from logs where id = :'log' and practice), :'owner'::uuid, 'creator owns practice log');
select ok(is_member(:'log'), 'owner starts active');
select caregiver_id as owner_cg from members where log_id = :'log' and role = 'owner' \gset
select isnt(:'owner_cg'::uuid, :'owner_nonce'::uuid, 'public owner attribution is not the supplied nonce');
select throws_ok(format('select create_log(%L, %L, true)', 'Owner', :'owner_nonce'), '23505', null,
                 'repeated create cannot bind a second log to the same recovery nonce');
select create_invite(:'log', true) as issued, create_invite(:'log', true)->>'code' as expired,
       create_invite(:'log', true)->>'code' as spare \gset
select :'issued'::jsonb->>'code' as code \gset

reset role;
select is((select count(*) from logs where owner_id = :'owner'), 1::bigint,
          'duplicate create leaves no orphan log');
select is((:'issued'::jsonb->>'expires_at')::timestamptz,
          (select expires_at from invites where code_hash = sha256(convert_to(:'code', 'UTF8'))),
          'owner sees exact server expiry');
select ok((select expires_at between now() + interval '10 minutes'
                                 and clock_timestamp() + interval '10 minutes'
           from invites where code_hash = sha256(convert_to(:'code', 'UTF8'))),
          'invite stored by hash with ten-minute lifetime');
update invites set expires_at = now() - interval '1 second' where code_hash = sha256(convert_to(:'expired', 'UTF8'));

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select format($$ {"v":2,"id":"20000000-0000-4000-8000-000000000001","type":"bottle","at":100,"by":"%s","hlc":[101,3]} $$,
              :'owner_cg') as line \gset
insert into events(log_id,line) values (:'log', :'line');
select results_eq(format('select id, type, at_ms, by_caregiver, hlc_w, hlc_c, created_by, line from events where log_id = %L', :'log'),
                  format('values (%L::uuid, %L::text, 100::bigint, %L::uuid, 101::bigint, 3, %L::uuid, %L::text)',
                         '20000000-0000-4000-8000-000000000001', 'bottle', :'owner_cg', :'owner', :'line'),
                  'trigger projects the envelope, retaining exact line and caller');
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', :'line'),
                 '23505', null, 'duplicate event ID rejected in same log');
-- Use a fresh ID for every invalid envelope so uniqueness cannot cause a false pass.
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        ((:'line'::jsonb || jsonb_build_object('id', gen_random_uuid())) || patch)::text),
                 state, null, label)
from (values (jsonb_build_object('by', :'guest_nonce'), '42501', 'wrong caregiver rejected'),
             ('{"by":null}'::jsonb, '42501', 'null caregiver rejected'),
             ('{"v":1}'::jsonb, '22023', 'v1 rejected')) t(patch, state, label);
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        ((:'line'::jsonb || jsonb_build_object('id', gen_random_uuid())) - field)::text),
                 '22023', null, 'missing event ' || field || ' rejected')
from (values ('id'), ('type')) t(field);
select throws_ok(format('insert into events(log_id,line,created_by) values (%L,%L,%L)', :'log',
                        (:'line'::jsonb || jsonb_build_object('id', gen_random_uuid()))::text, :'guest'),
                 '42501', null, 'cannot append on behalf of another user');
select put_summary(:'log', '{"last_feed_at_ms":90}', 100, 1);
select put_summary(:'log', '{"last_feed_at_ms":91}', 100, 2);
select put_summary(:'log', '{"last_feed_at_ms":92}', 99, 99);
select put_summary(:'log', '{"last_feed_at_ms":93}', 100, 2);
select is((select last_feed_at_ms from summary where log_id = :'log'), 91::bigint,
          'larger counter wins; older wall and equal HLC ignored');

set local request.jwt.claims to :'guest_claims';
select ok(not is_member(:'log'), 'stranger not a member');
select is_empty('select * from logs', 'stranger cannot read log');
select is_empty('select * from events', 'stranger cannot read events');
select is_empty('select * from summary', 'stranger cannot read summary');
select is_empty('select * from members', 'stranger cannot read members');
select throws_ok(format('select accept_invite(%L, %L, %L, true)', 'not-a-code', 'Guest', :'guest_nonce'),
                 '22023', null, 'unknown invite denied');
select throws_ok(format('select accept_invite(%L, %L, %L, true)', :'expired', 'Guest', :'guest_nonce'),
                 '22023', null, 'expired invite denied');
select throws_ok(format('select accept_invite(%L, %L, %L, false)', :'code', 'Guest', :'guest_nonce'),
                 '22023', null, 'real journal cannot accept practice invitation');
select is(accept_invite(:'code', 'Guest', :'guest_nonce', true), :'log'::uuid,
          'scope mismatch did not consume invite');
select is(membership_status(:'log', true), 'active', 'new account joins active');
select is(membership_status(:'log', false), 'removed', 'wrong scope does not expose status');
select is((select log_id from membership_for_caregiver(:'guest_nonce', true)), :'log'::uuid,
          'member recovers spent invite');
select is((select log_id from membership_for_caregiver(:'guest_nonce', false)), null::uuid, 'recovery checks journal scope');
select is((select log_id from membership_for_caregiver(:'owner_nonce', true)), null::uuid,
          'recovery requires the authenticated owner of the nonce');
select caregiver_id as guest_cg from members where user_id = :'guest' \gset
select isnt(:'guest_cg'::uuid, :'guest_nonce'::uuid, 'public partner attribution does not disclose recovery nonce');
-- Legacy pending rows must still fail closed.
reset role;
update members set status = 'pending' where log_id = :'log' and user_id = :'guest';
set local role authenticated;
select is((select status from members), 'pending', 'pending user sees only own membership');
select ok(not is_member(:'log'), 'pending user not active');
select is_empty('select * from logs', 'pending user cannot read log');
select is_empty('select * from events', 'pending user cannot read events');
select is_empty('select * from summary', 'pending user cannot read summary');
select throws_ok(format('select put_summary(%L,%L,200,0)', :'log', '{}'), '42501', null, 'pending user cannot write summary');
select throws_ok(format('select approve_member(%L,%L)', :'log', :'guest'), '42501', null, 'pending user cannot self-approve');
select throws_ok(format('update members set status = ''active'' where log_id = %L and user_id = %L', :'log', :'guest'),
                 '42501', null, 'pending user cannot self-approve through the table');
select is(membership_status(:'log', true), 'pending', 'failed self-approval leaves request pending');
select (:'line'::jsonb || jsonb_build_object('id', '20000000-0000-4000-8000-000000000002',
                                           'by', :'guest_cg'))::text as guest_line \gset
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', :'guest_line'),
                 '42501', null, 'pending user cannot append');

set local request.jwt.claims to :'third_claims';
select throws_ok(format('select accept_invite(%L,%L,%L,true)', :'code', 'Third', :'third_cg'),
                 '22023', null, 'different user cannot reuse consumed invite');
select accept_invite(:'spare', 'Third', :'third_cg', true) as joined_log \gset
select create_log('Third', gen_random_uuid(), true) as other_log \gset
select create_invite(:'other_log', true)->>'code' as second_invite \gset
set local request.jwt.claims to :'guest_claims';
select throws_ok(format('select accept_invite(%L, %L, %L, true)', :'second_invite', 'Guest', :'guest_nonce'),
                 '22023', null, 'one journal cannot bind a second membership');
select is(membership_status(:'other_log', true), 'removed', 'nonce conflict rolls back membership');
select is(accept_invite(:'second_invite', 'Guest', gen_random_uuid(), true), :'other_log'::uuid,
          'failed duplicate binding did not consume invite');
delete from members where log_id = :'other_log' and user_id = :'guest';
set local request.jwt.claims to :'owner_claims';
select approve_member(:'log', :'guest');
set local request.jwt.claims to :'guest_claims';
select ok(is_member(:'log'), 'approved user active');
select is((select count(*) from logs), 1::bigint, 'active user sees shared log');
select is((select count(*) from members), 3::bigint, 'active user sees all members');
select is((select line from events), :'line', 'active user sees owner event');
insert into events(log_id,line) values (:'log', :'guest_line');
select is((select created_by from events where by_caregiver = :'guest_cg'), :'guest'::uuid, 'active user can append');
select put_summary(:'log', '{"last_feed_at_ms":94}', 101, 0);
select is((select last_feed_at_ms from summary), 94::bigint, 'active user can advance shared summary');
update members set display_name = 'Renamed' where user_id = :'guest';
select is((select display_name from members where user_id = :'guest'), 'Renamed', 'own display name editable');
select is_empty(format('update members set display_name = %L where user_id = %L returning 1', 'No', :'owner'),
                'cannot edit another display name');
select throws_ok('update members set role = ''owner''', '42501', null, 'cannot grant self owner role');
select create_log('Guest', gen_random_uuid(), false) as separate_log \gset
select throws_ok(format('select create_invite(%L, true)', :'log'), '42501', null, 'owner of another log cannot invite here');
select throws_ok(format('select approve_member(%L,%L)', :'log', :'third'), '42501', null,
                 'owner of another log cannot approve here');
select is_empty(format('delete from members where log_id = %L and user_id = %L returning 1', :'log', :'third'),
                'owner of another log cannot remove peer here');
select is_empty(format('delete from members where user_id = %L returning 1', :'owner'), 'member cannot remove owner');
select is_empty(format('delete from logs where id = %L returning 1', :'log'), 'member cannot delete log');

set local request.jwt.claims to :'owner_claims';
select is_empty(format('delete from members where user_id = %L returning 1', :'owner'), 'owner cannot leave');
select is(membership_status(:'log', true), 'owner', 'denied owner leave preserves ownership');
select results_eq(format('delete from members where log_id = %L and user_id = %L and status = ''active''
                          returning user_id, display_name', :'log', :'third'),
                  format('values (%L::uuid, %L::text)', :'third', 'Third'),
                  'owner removes the selected member');
select create_invite(:'log', true)->>'code' as next_code \gset
select gen_random_uuid() as owner_phone, gen_random_uuid() as guest_phone, gen_random_uuid() as guest_spare \gset
insert into devices(id, log_id, user_id) values (:'owner_phone', :'log', :'owner');
insert into activity_tokens values (:'owner_phone', gen_random_uuid(), 'synthetic-owner');
set local request.jwt.claims to :'guest_claims';
insert into devices(id, log_id, user_id) values (:'guest_phone', :'log', :'guest'), (:'guest_spare', :'log', :'guest');
insert into activity_tokens values (:'guest_phone', gen_random_uuid(), 'synthetic-phone'),
                                   (:'guest_spare', gen_random_uuid(), 'synthetic-spare');
delete from members where log_id = :'log' and user_id = :'guest';
select ok(not is_member(:'log'), 'non-owner can leave');
select is(membership_status(:'log', true), 'removed', 'former member sees removed status after leaving');
select ok(is_member(:'separate_log'), 'leaving shared log preserves separate log membership');
select is_empty(format('select 1 from %I where %I = %L', relation, scope, :'log'), 'leaving revokes reads of ' || relation)
from (values ('logs', 'id'), ('events', 'log_id'), ('summary', 'log_id'), ('members', 'log_id')) t(relation, scope);
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        (:'guest_line'::jsonb || jsonb_build_object('id', gen_random_uuid()))::text),
                 '42501', null, 'former member cannot append after leaving');
select is((select log_id from membership_for_caregiver(:'guest_nonce', true)), null::uuid,
          'departed membership no longer recoverable');
reset role;
-- Bypass RLS: hidden push destinations could still receive pushes.
select is((select count(*) from devices where id in (:'guest_phone', :'guest_spare')), 0::bigint,
          'leaving deletes every guest device');
select is((select count(*) from activity_tokens where device_id in (:'guest_phone', :'guest_spare')), 0::bigint,
          'leaving deletes every guest activity token');
select is((select count(*) from devices d join activity_tokens t on t.device_id = d.id where d.id = :'owner_phone'),
          1::bigint, 'leaving preserves owner device and activity token');
set local role authenticated;
set local request.jwt.claims to :'third_claims';
select is(membership_status(:'log', true), 'removed', 'removed guest sees removed status');
select is_empty(format('select 1 from events where log_id = %L', :'log'), 'removed guest cannot read shared events');
select throws_ok(format('select accept_invite(%L,%L,%L,true)', :'spare', 'Third', :'third_cg'),
                 '22023', null, 'removed guest cannot reuse spent code');
select accept_invite(:'next_code', 'Third', :'guest_cg', true) as new_join \gset
select isnt((select caregiver_id from members where user_id = :'third' and log_id = :'log'), :'guest_cg'::uuid,
            'supplying departed caregiver ID as a nonce does not reassign attribution');
set local request.jwt.claims to :'owner_claims';
select throws_ok(format('select approve_member(%L,%L)', :'log', :'third'), '22023', null,
                 'legacy approval rejects an already active member');
set local request.jwt.claims to :'third_claims';
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log',
                        (:'guest_line'::jsonb || jsonb_build_object('id', gen_random_uuid()))::text),
                 '42501', null, 'new member cannot append under historical attribution');
reset role;
select is((select consumed_by from invites where code_hash = sha256(convert_to(:'code', 'UTF8'))),
          :'guest'::uuid, 'leaving does not reopen a spent invite');
delete from auth.users where id = :'guest';
select is_empty(format('select 1 from invites where code_hash = sha256(convert_to(%L, ''UTF8''))', :'code'),
                'deleting the consumer removes the spent invite even while the shared log exists');
select is((select consumed_by from invites where code_hash = sha256(convert_to(:'spare', 'UTF8'))),
          :'third'::uuid, 'another consumer retains their spent invite');
select (:'line'::jsonb->>'id')::uuid as event_id \gset
select is((select count(*) from push_jobs where log_id = :'log' and source_event_id = :'event_id'), 1::bigint,
          'event insert creates exactly one push job for this log');
insert into push_deliveries(event_id, device_id, kind) values (:'event_id', :'owner_phone', 'background');
insert into la_sessions(log_id, start_id, state, started_at_ms) values (:'log', :'event_id', 'open', 100);
set local role authenticated;
set local request.jwt.claims to :'owner_claims';
delete from logs where id = :'log';
select is(membership_status(:'log', true), 'removed', 'owner sees removed status after log deletion');
set local request.jwt.claims to :'third_claims';
select is(membership_status(:'log', true), 'removed', 'active peer sees removed status after log deletion');
reset role;
select is_empty(format('select 1 from logs where id = %L', :'log'), 'owner can delete log');
select is_empty(format('select 1 from %I where log_id = %L', relation, :'log'), 'log deletion cascades to ' || relation)
from (values ('events'), ('members'), ('invites'), ('devices'), ('summary'), ('push_jobs'), ('la_sessions')) t(relation);
select is_empty(format('select 1 from activity_tokens where device_id = %L', :'owner_phone'), 'log deletion clears activity tokens');
select is_empty(format('select 1 from push_deliveries where event_id = %L', :'event_id'), 'log deletion clears push deliveries');
select is_empty(format('select 1 from membership_private.recovery where log_id = %L', :'log'), 'log deletion clears recovery bindings');
select is_empty(format('select 1 from membership_private.device_recovery where log_id = %L', :'log'),
                'log deletion clears device bindings');

select * from finish();
rollback;
