begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as guest,
       gen_random_uuid() as owner_phone, gen_random_uuid() as owner_pad,
       gen_random_uuid() as guest_phone, gen_random_uuid() as guest_pad \gset
insert into auth.users(id) values (:'owner'), (:'guest');
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims \gset

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', :'owner_phone', true) as log \gset
select caregiver_id as owner_id from members where log_id = :'log' \gset
select create_invite(:'log', true)->>'code' as own,
       create_invite(:'log', true)->>'code' as first,
       create_invite(:'log', true)->>'code' as second,
       create_invite(:'log', true)->>'code' as replay,
       create_invite(:'log', true)->>'code' as expired \gset
reset role;
update invites set expires_at = now() where code_hash = sha256(convert_to(:'expired', 'UTF8'));
set local role authenticated;
select is(invite_member_name(:'expired', true), null, 'expired code hides even the owner name');
select is(invite_member_name(:'own', false), null, 'wrong scope hides owner name');
select is(invite_member_name('unknown', true), null, 'unknown code returns no name');
select is(invite_member_name(:'own', true), 'Owner', 'owner previews own name');
select is(accept_invite(:'own', null, :'owner_pad', true), :'log'::uuid, 'owner joins on second device');
select is(invite_member_name(:'own', true), null, 'spent code hides owner name');
select is(membership_status(:'log', true), 'owner', 'second owner device keeps ownership');
select is((select join_id from membership_for_caregiver(nonce, true)), :'owner_id'::uuid,
          'owner device keeps attribution: ' || device)
from (values ('phone', :'owner_phone'::uuid), ('tablet', :'owner_pad'::uuid)) d(device, nonce);

set local request.jwt.claims to :'guest_claims';
select is(invite_member_name(:'first', true), null, 'new account cannot see owner name');
select throws_ok(format('select accept_invite(%L, %L, %L, true)', :'first', name, :'guest_phone'),
                 '22004', null, 'new account rejected: ' || reason)
from (values ('missing', null), ('blank', E' \t\n '), ('too long', repeat('a', 41))) t(reason, name);
select is(membership_status(:'log', true), 'removed', 'invalid name leaves no membership');
select is(accept_invite(:'first', ' Guest ', :'guest_phone', true), :'log'::uuid,
          'failed validation leaves invite usable');
select is(membership_status(:'log', true), 'active', 'new member joins without approval');
select caregiver_id as guest_id from members where log_id = :'log' and user_id = :'guest' \gset
select is(invite_member_name(:'second', true), 'Guest', 'second device previews trimmed name');
select is(accept_invite(:'second', 'Ignored', :'guest_pad', true), :'log'::uuid, 'second device joins');
select is(invite_member_name(:'replay', true), 'Guest', 'second device cannot overwrite name');
select is(accept_invite(:'replay', null, :'guest_pad', true), :'log'::uuid,
          'fresh invite accepts a nonce already bound to this log');
select throws_ok(format('select create_log(%L, %L, true)', 'Guest', :'guest_pad'), '23505', null,
                 'creating another log cannot claim a second-device nonce');
select throws_ok(format('select accept_invite(%L, null, %L, true)', code, :'guest_pad'),
                 '22023', 'Invalid invite', 'single use: ' || scenario)
from (values ('owner self-scan', :'own'), ('new member', :'first'), ('second device', :'second'),
             ('same nonce', :'replay')) t(scenario, code);
select is((select join_id from membership_for_caregiver(nonce, true)), :'guest_id'::uuid,
          'both devices recover the same caregiver: ' || device)
from (values ('phone', :'guest_phone'::uuid), ('tablet', :'guest_pad'::uuid)) d(device, nonce);

insert into devices(id, log_id, user_id) values (gen_random_uuid(), :'log', :'guest'),
                                              (gen_random_uuid(), :'log', :'guest');
delete from members where log_id = :'log' and user_id = :'guest';
reset role;
select is_empty(format('select from membership_private.device_recovery where log_id = %L and user_id = %L',
                       :'log', :'guest'), 'Leave clears both nonces');
select is_empty(format('select from devices where log_id = %L and user_id = %L', :'log', :'guest'),
                'Leave clears both devices');

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_invite(:'log', true)->>'code' as fresh, create_invite(:'log', true)->>'code' as extra \gset
set local request.jwt.claims to :'guest_claims';
select accept_invite(:'fresh', 'New', :'guest_phone', true) as rejoined \gset
select accept_invite(:'extra', 'New', :'guest_pad', true) as extra_joined \gset
insert into devices(id, log_id, user_id) values (gen_random_uuid(), :'log', :'guest'),
                                              (gen_random_uuid(), :'log', :'guest');
set local request.jwt.claims to :'owner_claims';
delete from members where log_id = :'log' and user_id = :'guest';
reset role;
select is_empty(format('select from membership_private.device_recovery where log_id = %L and user_id = %L',
                       :'log', :'guest'), 'Remove clears both nonces');
select is_empty(format('select from devices where log_id = %L and user_id = %L', :'log', :'guest'),
                'Remove clears both devices');
select is((select count(*) from membership_private.device_recovery where log_id = :'log'), 2::bigint,
          'both owner nonces survive');

select * from finish();
rollback;
