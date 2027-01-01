begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as partner, gen_random_uuid() as peer,
       gen_random_uuid() as pending, gen_random_uuid() as outsider,
       gen_random_uuid() as owner_id, gen_random_uuid() as partner_id, gen_random_uuid() as peer_id,
       gen_random_uuid() as log, gen_random_uuid() as other \gset
insert into auth.users(id) values (:'owner'), (:'partner'), (:'peer'), (:'pending'), (:'outsider');
insert into auth.identities(user_id, provider_id, provider, identity_data)
  values (:'outsider', :'outsider', 'apple', jsonb_build_object('sub', :'outsider'));
insert into logs(id, owner_id, practice) values (:'log', :'owner', true), (:'other', :'outsider', true);
insert into members(log_id, user_id, caregiver_id, display_name, role, status) values
  (:'log', :'partner', :'partner_id', 'Ari', 'member', 'active'),
  (:'log', :'peer', :'peer_id', 'Bo', 'member', 'active'),
  (:'log', :'owner', :'owner_id', 'Zee', 'owner', 'active'),
  (:'log', :'pending', gen_random_uuid(), 'Lee', 'member', 'pending'),
  (:'other', :'outsider', gen_random_uuid(), 'Sam', 'owner', 'active');
insert into invites(log_id, code_hash, expires_at)
  values (:'log', sha256(convert_to('expired', 'UTF8')), now());
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'partner', 'role', 'authenticated')::text as partner_claims,
       json_build_object('sub', :'peer', 'role', 'authenticated')::text as peer_claims,
       json_build_object('sub', :'pending', 'role', 'authenticated')::text as pending_claims,
       json_build_object('sub', :'outsider', 'role', 'authenticated')::text as outsider_claims,
       format('select * from log_roster(%L, true)', :'log') as roster,
       format('select display_name from members where log_id = %L', :'log') as names \gset

set local role anon;
select ok(not has_function_privilege('anon', 'public.log_roster(uuid,boolean)', 'execute'),
          'anonymous clients lack EXECUTE');
select throws_ok(:'roster', '42501', null, 'anonymous clients cannot call roster');
select throws_ok(:'names', '42501', null, 'anonymous clients cannot read members');

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select results_eq(:'roster', format(
  'values (%L::uuid, ''Zee'', ''owner'', %L::uuid),
          (%L::uuid, ''Ari'', ''partner'', %L::uuid),
          (%L::uuid, ''Bo'', ''partner'', %L::uuid)',
  :'owner', :'owner_id', :'partner', :'partner_id', :'peer', :'peer_id'),
  'owner sees only active accounts, owner first, with all join IDs');
select set_eq(:'names', $$values ('Zee'), ('Ari'), ('Bo'), ('Lee')$$,
              'direct owner reads still include pending rows');
select throws_ok(format('select * from log_roster(%L, false)', :'log'), '42501', null,
                 'wrong practice scope denies even the owner');
select throws_ok(format('select * from log_roster(%L, true)', :'other'), '42501', null,
                 'ownership does not cross logs');
select is_empty(format('select * from members where log_id = %L', :'other'),
                'direct owner reads do not cross logs');

set local request.jwt.claims to :'partner_claims';
select results_eq(:'roster', format(
  'values (%L::uuid, ''Zee'', ''owner'', %L::uuid),
          (%L::uuid, ''Ari'', ''partner'', %L::uuid),
          (%L::uuid, ''Bo'', ''partner'', %L::uuid)',
  :'owner', :'owner_id', :'partner', :'partner_id', :'peer', :'peer_id'),
  'partner sees the same active accounts, with the IDs their entries carry');
select set_eq(:'names', $$values ('Zee'), ('Ari'), ('Bo'), ('Lee')$$,
              'direct partner reads still include pending rows');
select is((select caregiver_id from members where log_id = :'log' and user_id = :'peer'), :'peer_id'::uuid,
          'the same IDs direct reads give');

set local request.jwt.claims to :'pending_claims';
select throws_ok(:'roster', '42501', null, 'pending caller denied');
select results_eq(:'names', $$values ('Lee')$$, 'pending caller sees only self via direct reads');

set local request.jwt.claims to :'outsider_claims';
select throws_ok(format('select accept_invite(%L, ''Sam'', gen_random_uuid(), true)', code),
                 '22023', 'Invalid invite', code || ' invite rejected')
  from (values ('invalid'), ('expired')) t(code);
select throws_ok(:'roster', '42501', null, 'failed invites grant no roster access to non-member');
select is_empty(:'names', 'failed invites grant no direct access to non-member');

set local request.jwt.claims to :'owner_claims';
delete from members where log_id = :'log' and user_id = :'partner';
set local request.jwt.claims to :'partner_claims';
select throws_ok(:'roster', '42501', null, 'removed caller denied');
select is_empty(:'names', 'removed caller loses direct access');

set local request.jwt.claims to :'owner_claims';
select end_sharing(:'log', true);
select throws_ok(:'roster', '42501', null, 'owner loses roster access after ending sharing');
set local request.jwt.claims to :'peer_claims';
select throws_ok(:'roster', '42501', null, 'remaining partner loses roster access after end');

select * from finish();
rollback;
