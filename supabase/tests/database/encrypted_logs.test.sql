begin;
\ir ../encrypted_log.psql

\set phone '20000000-0000-4000-8000-000000000001'
\set tablet '20000000-0000-4000-8000-000000000002'
\set ben_phone '20000000-0000-4000-8000-000000000003'
create function pg_temp.start(log uuid, nonce uuid, key text default 'key') returns jsonb language sql as $$
  select public.start_log(log, sha256(key::bytea), pg_temp.box(285), nonce) $$;
create function pg_temp.join_with(code text, nonce uuid default gen_random_uuid(), fill text default 'ab') returns jsonb
language sql as $$ select public.join_log(code, pg_temp.box(285, fill), nonce) $$;
create function pg_temp.own_id(log uuid) returns uuid language sql as $$
  select caregiver_id from public.members where log_id = log and user_id = auth.uid() $$;
create function pg_temp.kept_id(account uuid) returns uuid language sql security definer as $$
  select caregiver_id from membership_private.caregivers where user_id = account $$;
create function pg_temp.bindings() returns bigint language sql security definer as $$
  select count(*) from membership_private.device_recovery $$;

-- Who may ask
create temporary table calls(call text, member_only boolean);
insert into calls values
  (format('select start_log(%L, sha256(''key''), pg_temp.box(285), gen_random_uuid())', :'log3'), false),
  ('select look_at_invite(''code'')', false), ('select join_log(''code'', pg_temp.box(285), gen_random_uuid())', false),
  ('select my_logs()', false), ('select my_log_by_nonce(gen_random_uuid())', false),
  (format('select log_status(%L)', :'log'), false), (format('select log_people(%L)', :'log'), true),
  (format('select add_upload(%L, gen_random_uuid(), pg_temp.box(2077), null, null)', :'log'), true),
  (format('select put_widget_box(%L, gen_random_uuid(), pg_temp.box(8221))', :'log'), true);
grant select on calls to anon, authenticated;
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select throws_ok(call, '42501', null, 'signed out: ' || call) from calls;
select throws_ok('select * from uploads', '42501', null, 'signed out: no uploads');
set local role authenticated;
select pg_temp.sign_in(:'plain');
select throws_ok(call, '42501', 'Sign in with Apple required', 'no Apple account: ' || call) from calls where not member_only;
select throws_ok(call, '42501', 'Active membership required', 'not in the log: ' || call) from calls where member_only;

-- Start
select pg_temp.sign_in(:'anna');
select pg_temp.start(:'log', :'phone') as started \gset
select is(pg_temp.start(:'log', :'phone'), :'started'::jsonb, 'the same start again gets the same answer');
select is((select count(*) from members where log_id = :'log'), 1::bigint, 'and changes nothing');
select throws_ok(format('select pg_temp.start(%L, %L, %L)', log, nonce, key), '23505', 'Already used', 'refused: ' || what)
from (values ('another key for this log', :'log', :'phone', 'other'), ('another phone for this log', :'log', :'tablet', 'key'),
             ('a second log on this phone', :'log2', :'phone', 'key')) t(what, log, nonce, key);
select is_empty(format('select from logs where id = %L', :'log2'), 'a refused start leaves no log');
select pg_temp.sign_in(:'cleo');
select throws_ok(format('select pg_temp.start(%L, %L)', :'log', :'phone'), '23505', 'Already used',
                 'refused: the log of someone else');
select throws_ok(format('select start_log(%s)', args), state, null, 'refused: ' || what) from (values
  ('no ID', '22004', 'null, sha256(''key''), pg_temp.box(285), gen_random_uuid()'),
  ('no nonce', '22004', 'gen_random_uuid(), sha256(''key''), pg_temp.box(285), null'),
  ('no key check', '23514', 'gen_random_uuid(), null, pg_temp.box(285), gen_random_uuid()'),
  ('a short key check', '23514', 'gen_random_uuid(), ''\x01'', pg_temp.box(285), gen_random_uuid()'),
  ('no name', '23514', 'gen_random_uuid(), sha256(''key''), null, gen_random_uuid()'),
  ('a readable name', '23514', 'gen_random_uuid(), sha256(''key''), ''Cleo'', gen_random_uuid()')) t(what, state, args);

-- What the tables take, whoever asks
reset role;
select throws_ok(statement, '23514', null, 'refused: ' || what) from (values
  ('an encrypted practice log', 'update logs set practice = true'), ('an ended encrypted log', 'update logs set ended_at = now()'),
  ('a readable name beside the box', 'update members set display_name = ''Anna'''),
  ('a name box with a version of its own', 'update members set name_box = ''\x02'' || substr(name_box, 2)'),
  ('a longer name box', 'update members set name_box = name_box || ''\x00''')) t(what, statement);
set local role authenticated;

-- Invite: looking keeps it, joining uses it
select pg_temp.sign_in(:'anna');
select throws_ok('update members set display_name = ''Anna''', '42501', null, 'nobody writes a name to the table');
select create_invite(:'log', false) as invite \gset
select :'invite'::jsonb->>'code' as code, pg_temp.code(:'log') as spare, pg_temp.code(:'log') as expired \gset
select ok((:'invite'::jsonb->>'expires_at')::timestamptz between now() + interval '9 minutes' and clock_timestamp() + interval '10 minutes',
          'a code lasts ten minutes');
reset role;
update invites set expires_at = now() where code_hash = sha256(convert_to(:'expired', 'UTF8'));
set local role authenticated;
select is(look_at_invite(:'code')->>'name_box', pg_temp.box(285)::text, 'someone in the log sees their own name box');
select pg_temp.sign_in(:'ben');
select is(look_at_invite(:'code'), jsonb_build_object('log_id', :'log', 'key_check', sha256('key'), 'name_box', null),
          'someone new sees the log and its key check, no name');
select is(look_at_invite(:'code')->>'log_id', :'log', 'looking twice is fine');
select throws_ok(format('select create_invite(%L, false)', :'log'), '42501', null, 'only the owner makes a code');
select throws_ok(format('select %s', call), '22023', 'Invalid invite', what || ': ' || call)
from (values ('unknown', 'code'), ('expired', :'expired'), ('null', null)) c(what, code)
cross join lateral (values (format('look_at_invite(%L)', code)), (format('pg_temp.join_with(%L)', code))) t(call);
select throws_ok(format('select join_log(%L, %s)', :'code', args), state, null, 'refused: ' || what) from (values
  ('no name', '23514', 'null, gen_random_uuid()'), ('a readable name', '23514', '''Ben'', gen_random_uuid()'),
  ('no nonce', '22004', 'pg_temp.box(285), null')) t(what, state, args);
select is(pg_temp.join_with(:'code', :'ben_phone', 'b0')->'others', jsonb_build_array(jsonb_build_object('user_id', :'anna',
          'name_box', pg_temp.box(285))), 'a refusal used nothing: the code still lets Ben in');
select throws_ok(format('select %s', call), '22023', 'Invalid invite', 'used: ' || call)
from unnest(array[format('look_at_invite(%L)', :'code'), format('pg_temp.join_with(%L)', :'code')]) call;
select pg_temp.sign_in(:'cleo');
select throws_ok(format('select pg_temp.join_with(%L)', :'code'), '22023', 'Invalid invite', 'nor for anyone else');

-- Members who scan a code keep name, role and ID. The code is used up.
select pg_temp.sign_in(:'anna');
select is(pg_temp.join_with(:'spare', :'tablet', 'ff')->>'caregiver_id', :'started'::jsonb->>'caregiver_id', 'the owner scans their own code');
select is(log_status(:'log')->>'status', 'owner', 'and stays the owner');
select is(log_people(:'log')->'people'->0->>'name_box', pg_temp.box(285)::text, 'under the same name');
select is(my_log_by_nonce(phone)->>'log_id', :'log', 'both phones find the log') from (values (:'phone'::uuid), (:'tablet')) t(phone);
select pg_temp.code(:'log') as again \gset
select pg_temp.sign_in(:'ben');
select pg_temp.own_id(:'log') as ben_id \gset
select is(pg_temp.join_with(:'again', :'ben_phone', 'ff')->>'caregiver_id', :'ben_id', 'so does a member');
select throws_ok(format('select pg_temp.join_with(%L)', :'again'), '22023', 'Invalid invite', 'whose code is used too');

-- Looking up
select is(my_logs()->0, my_log_by_nonce(:'ben_phone'), 'one description of a log everywhere');
select is(jsonb_array_length(my_logs()), 1, 'one entry per log');
select is(my_log_by_nonce(:'phone'), null, 'the nonce of someone else finds nothing');
select is(log_status(:'log'), jsonb_build_object('log_id', :'log', 'status', 'active'), 'a member is active');
select is(jsonb_path_query_array(log_people(:'log'), '$.people[*].role'), '["owner", "member"]', 'the owner comes first');
select pg_temp.sign_in(:'cleo');
select is(my_logs(), '[]', 'a stranger has no log');
select is(log_status(id)->>'status', 'removed', 'and gets the answer of a log that isn''t there')
from (values (:'log'::uuid), (gen_random_uuid()), (null)) t(id);
select is_empty('select * from logs', 'nor sees one');
select is_empty('select * from members', 'or who is in it');

-- Older apps never hear of it
select pg_temp.sign_in(:'ben');
select is_empty(format('select * from membership_for_caregiver(%L, false)', :'ben_phone'), 'no membership');
select is(membership_status(:'log', false), 'removed', 'no status');
select is(account_logs(false), '{"logs": [], "was_in_log": false}', 'no log of this account');

-- Phones: registration, coming back, a second one
select lives_ok(format('select register_push_device_with_widget_key(%L, %L, ''aa'', %L, sha256(''ben''))', :'ben_phone', :'log', :'ben_id'),
                'a member registers a phone');
select throws_ok(format('select register_push_device(%L, %L, ''aa'', %L)', :'tablet', :'log', :'started'::jsonb->>'caregiver_id'),
                 '42501', null, 'under their own ID only');
select is_empty(format('select * from members_on_several_devices(%L, false)', :'log'), 'one phone each');
select is(return_to_log(:'log', gen_random_uuid(), false), :'ben_id'::uuid, 'a new phone comes back under the same ID');
select register_push_device(gen_random_uuid(), :'log', 'ab', :'ben_id');
select pg_temp.sign_in(:'anna');
select results_eq(format('select * from members_on_several_devices(%L, false)', :'log'), array[:'ben'::uuid], 'others see that');
select is_empty('select * from devices', 'but no phone of someone else');
select pg_temp.sign_in(:'cleo');
select throws_ok(statement, state, null, 'a stranger: ' || statement) from (values
  ('42501', format('select register_push_device(%L, %L, ''aa'', %L)', :'phone', :'log', :'ben_id')),
  ('42501', format('insert into devices(id, log_id, user_id) values (%L, %L, %L)', :'phone', :'log', :'cleo')),
  ('22023', format('select return_to_log(%L, %L, false)', :'log', :'ben_phone')),
  ('42501', format('select * from members_on_several_devices(%L, false)', :'log'))) t(state, statement);

-- Remove and leave
select pg_temp.sign_in(:'ben');
select is_empty(format('delete from members where user_id = %L returning 1', :'anna'), 'a member can''t remove the owner');
select is_empty(format('delete from logs where id = %L returning 1', :'log'), 'or delete the log');
select pg_temp.sign_in(:'anna');
select is_empty(format('delete from members where user_id = %L returning 1', :'anna'), 'the owner can''t leave');
select pg_temp.code(:'log') as open_code \gset
select results_eq(format('delete from members where log_id = %L and user_id = %L returning caregiver_id', :'log', :'ben'),
                  array[:'ben_id'::uuid], 'the owner removes Ben');
select pg_temp.sign_in(:'ben');
select is(log_status(:'log')->>'status', 'removed', 'Ben is out');
select is(my_logs(), '[]', 'without a log');
select is(my_log_by_nonce(:'ben_phone'), null, 'his phone finds none');
select is_empty('select * from devices', 'and isn''t registered anymore');
select throws_ok(call, '42501', 'Active membership required', 'removed: ' || call) from calls where member_only;
select throws_ok(format('select return_to_log(%L, %L, false)', :'log', :'ben_phone'), '22023', null, 'and can''t come back on his own');
select throws_ok(format('select pg_temp.join_with(%L)', :'open_code'), '22023', 'Invalid invite', 'nor with a code from before');

-- One caregiver ID per account
select is(pg_temp.kept_id(:'ben'), :'ben_id'::uuid, 'the ID stays when someone is removed');
select pg_temp.start(:'log2', gen_random_uuid())->>'caregiver_id' as in_two \gset
select is(:'in_two'::text, :'ben_id', 'a log of his own uses it');
select pg_temp.sign_in(:'anna');
select pg_temp.code(:'log') as back \gset
select pg_temp.sign_in(:'ben');
select pg_temp.join_with(:'back', :'phone')->>'caregiver_id' as new_id \gset
select isnt(:'new_id'::text, :'ben_id', 'removed and invited again: a new ID');
select is(pg_temp.kept_id(:'ben'), :'new_id'::uuid, 'kept from then on');
select is(pg_temp.own_id(:'log2'), :'ben_id'::uuid, 'his other log keeps the ID it has');
select is(my_log_by_nonce(:'ben_phone'), null, 'the phone from before stays out');
delete from members where log_id = :'log' and user_id = :'ben';
select is(log_status(:'log')->>'status', 'removed', 'a member leaves');
select pg_temp.sign_in(:'anna');
select pg_temp.code(:'log') as back \gset
select pg_temp.sign_in(:'ben');
select isnt(pg_temp.join_with(:'back')->>'caregiver_id', :'new_id', 'left and invited again: a new ID');
select pg_temp.kept_id(:'ben') as ben_now \gset
select pg_temp.sign_in(:'anna');
select pg_temp.code(:'log') as first \gset
select pg_temp.sign_in(:'cleo');
select is(pg_temp.kept_id(:'cleo'), null, 'nothing is kept about someone who never shared');
select throws_ok(format('select join_log(%L, pg_temp.box(285), null)', :'first'), '22004', null, 'a refused try');
select is(pg_temp.kept_id(:'cleo'), null, 'changes that not');
select ok(pg_temp.join_with(:'first')->>'caregiver_id' <> all(array[:'ben_now', :'started'::jsonb->>'caregiver_id']), 'someone new: a new ID');

-- A nonce belongs to one log.
select pg_temp.sign_in(:'ben');
select pg_temp.code(:'log2') as other_code \gset
select pg_temp.sign_in(:'anna');
select pg_temp.bindings() as bound \gset
select throws_ok(format('select pg_temp.join_with(%L, %L)', :'other_code', :'phone'), '23505', 'Already used', 'a phone in one log can''t join another');
select is(look_at_invite(:'other_code')->>'log_id', :'log2', 'the code is still good');
select is(log_status(:'log2')->>'status', 'removed', 'and nobody joined');
select is(pg_temp.bindings(), :bound::bigint, 'or registered a phone');
select is(pg_temp.join_with(:'other_code')->>'caregiver_id', :'started'::jsonb->>'caregiver_id', 'one account in two logs has one ID');
select is(jsonb_path_query_array(my_logs(), '$[*].log_id') @> jsonb_build_array(:'log', :'log2'), true, 'and finds both');

-- Delete: everything goes at once. Then both share again.
select add_upload(:'log', gen_random_uuid(), pg_temp.box(2077), null, pg_temp.box(8221)) \g /dev/null
reset role;
select isnt_empty(format('select from %s where log_id = %L', t, :'log'), 'before: ' || t) from unnest(array['members', 'uploads', 'widget_boxes',
  'invites', 'membership_private.device_recovery', 'push_private.marks']) t;
set local role authenticated;
select throws_ok(format('select end_sharing(%L, false)', :'log'), '42501', null, 'an encrypted log can''t be ended');
select results_eq(format('delete from logs where id = %L returning id', :'log'), array[:'log'::uuid], 'the owner deletes it');
select is(log_status(:'log')->>'status', 'removed', 'gone for the owner');
select is(my_log_by_nonce(:'phone'), null, 'whose phone finds none');
select pg_temp.sign_in(:'ben');
select is(log_status(:'log')->>'status', 'removed', 'and for a member');
reset role;
select is_empty(format('select from %s where log_id = %L', t, :'log'), 'after: ' || t) from unnest(array['members', 'uploads', 'widget_boxes',
  'invites', 'devices', 'membership_private.device_recovery', 'push_private.marks']) t;
set local role authenticated;
select pg_temp.sign_in(:'anna');
select is(pg_temp.start(:'log3', :'phone')->>'caregiver_id', :'started'::jsonb->>'caregiver_id', 'sharing again: the owner keeps the ID, the phone its nonce');
select pg_temp.code(:'log3') as code \gset
select pg_temp.sign_in(:'ben');
select is(pg_temp.join_with(:'code')->>'caregiver_id', :'ben_now', 'so does the other');

-- Delete account, as the function does it
set local role service_role;
delete from logs where owner_id = :'anna';
delete from members where user_id = :'anna';
reset role;
delete from auth.users where id = :'anna';
select is(pg_temp.kept_id(:'anna'), null, 'the ID goes with the account');
set local role authenticated;
select is(log_status(:'log3')->>'status', 'removed', 'and so do its logs');
select isnt(pg_temp.kept_id(:'ben'), null, 'others keep theirs');

select * from finish();
rollback;
