begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as guest, gen_random_uuid() as stranger,
       gen_random_uuid() as first, gen_random_uuid() as second, gen_random_uuid() as removal,
       gen_random_uuid() as other_removal, gen_random_uuid() as sex_change, gen_random_uuid() as third,
       gen_random_uuid() as fourth, gen_random_uuid() as unseen, gen_random_uuid() as skipped,
       gen_random_uuid() as included_date, gen_random_uuid() as included_sex, gen_random_uuid() as edit,
       gen_random_uuid() as joined_edit \gset
insert into auth.users(id) select unnest(array[:'owner', :'guest', :'stranger']::uuid[]);
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest', :'stranger');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims,
       json_build_object('sub', :'stranger', 'role', 'authenticated')::text as stranger_claims \gset

-- One field of a request. seen: what its phone had shown before. agreed: the revision an "include" was about.
create function pg_temp.change(id uuid, value text, wall bigint, seen uuid[] default '{}', agreed bigint default null)
returns jsonb language sql as $$
  select jsonb_build_object('id', id, 'value', value, 'wall', wall, 'counter', 0, 'seen', seen, 'agreed', agreed);
$$;
create function pg_temp.birth(log uuid, change jsonb) returns public.birth_details language sql as $$
  select put_birth_details(log, jsonb_build_object('birth_date', change));
$$;

set local role authenticated;
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', gen_random_uuid(), false) as log \gset
select create_invite(:'log', false)->>'code' as code \gset
set local request.jwt.claims to :'guest_claims';
select accept_invite(:'code', 'Guest', gen_random_uuid(), false);

set local request.jwt.claims to :'owner_claims';
select is_empty('select * from birth_details', 'a new log has no row');
select is((put_birth_details(:'log', '{}')).revision, 0::bigint, 'nothing to change writes nothing');
select is_empty('select * from birth_details', 'and leaves no row');
select is((pg_temp.birth(:'log', pg_temp.change(:'first', '2026-08-06', 100, agreed => 0))).revision,
          1::bigint, 'an included value is taken while the log is as the caregiver saw it');
select is((pg_temp.birth(:'log', pg_temp.change(:'first', '2026-08-06', 100, agreed => 0))).revision,
          1::bigint, 'sent again after a lost reply, it changes nothing');
select is((pg_temp.birth(:'log', pg_temp.change(gen_random_uuid(), '2026-08-08', 900, agreed => 0))).birth_date,
          '2026-08-06'::date, 'the log keeps what it got since the question');
select is((select revision from birth_details), 1::bigint, 'a change not taken leaves the revision');

set local request.jwt.claims to :'guest_claims';
select is((select birth_date from birth_details), '2026-08-06'::date, 'members read the row');
select is((put_birth_details(:'log', jsonb_build_object('sex', pg_temp.change(:'sex_change', 'female', 50)))).birth_date,
          '2026-08-06'::date, 'the other field stays');
select is((pg_temp.birth(:'log', pg_temp.change(gen_random_uuid(), '2026-08-05', 90))).birth_date,
          '2026-08-06'::date, 'an older value loses');
select is((pg_temp.birth(:'log', pg_temp.change(:'second', '2026-08-07', 110))).birth_date,
          '2026-08-07'::date, 'a later value wins');
select is((pg_temp.birth(:'log', pg_temp.change(:'third', '2026-08-04', 10, array[:'skipped', :'second']::uuid[]))).birth_date,
          '2026-08-04'::date, 'a value whose phone had seen the last one replaces it, even with an older clock');
select is((pg_temp.birth(:'log', pg_temp.change(:'skipped', '2026-08-03', 9000))).birth_date,
          '2026-08-04'::date, 'a value its phone had replaced arrives late: it stays replaced');

select is((pg_temp.birth(:'log', pg_temp.change(:'removal', null, 5))).birth_date,
          null, 'a removal wins over a value it had not seen, even with an older clock');
select is((pg_temp.birth(:'log', pg_temp.change(:'unseen', '2026-08-01', 5000))).birth_date,
          null, 'a phone that never saw the removal cannot undo it');
select is((pg_temp.birth(:'log', pg_temp.change(gen_random_uuid(), '2026-08-01', 5000, array[:'other_removal']::uuid[]))).birth_date,
          null, 'another removal does not count');
select is((pg_temp.birth(:'log', pg_temp.change(:'other_removal', null, 6000))).birth_date_id,
          :'removal'::uuid, 'the first of two removals stays');
select is((pg_temp.birth(:'log', pg_temp.change(:'fourth', '2026-08-02', 20, array[:'removal']::uuid[]))).birth_date,
          '2026-08-02'::date, 'a phone that saw the removal can set a value again');
select is((pg_temp.birth(:'log', pg_temp.change(:'removal', null, 9000))).birth_date,
          '2026-08-02'::date, 'that removal arriving again does not win again');
select is((pg_temp.birth(:'log', pg_temp.change(:'unseen', '2026-08-01', 9000))).birth_date,
          '2026-08-02'::date, 'a value that lost does not win when sent again');
select is((pg_temp.birth(:'log', pg_temp.change(:'second', null, 9000, array[:'fourth']::uuid[]))).birth_date,
          '2026-08-02'::date, 'nothing counts twice, whatever else it says');
select is((pg_temp.birth(:'log', pg_temp.change(:'edit', null, 9000, array[:'fourth']::uuid[]))).birth_date,
          null, 'removed a second time');
select is((pg_temp.birth(:'log', pg_temp.change(gen_random_uuid(), '2026-08-03', 9000, array[:'edit']::uuid[]))).birth_date,
          '2026-08-03'::date, 'and set a third time');
select is((pg_temp.birth(:'log', pg_temp.change(:'removal', null, 9000))).birth_date,
          '2026-08-03'::date, 'the first removal does not win after a second one either');
select is((select sex from birth_details), 'female', 'sex survived every birth date change');
select put_birth_details(:'log', jsonb_build_object('sex', pg_temp.change(gen_random_uuid(), 'female', 1, array[null]::uuid[])));
select is((select array_position(decided, null) from birth_details), null, 'an empty ID is not kept');
select ok((put_birth_details(:'log', jsonb_build_object('sex', pg_temp.change(gen_random_uuid(), 'male', 9000000000000000)))).sex_wall
          <= floor(extract(epoch from clock_timestamp()) * 1000), 'a clock in the future is cut to the server time');

-- Included while joining, stored, but the reply got lost. The caregiver then removes the date.
set local request.jwt.claims to :'owner_claims';
select create_log('Owner', gen_random_uuid(), false) as joined \gset
select is((put_birth_details(:'joined', jsonb_build_object(
            'birth_date', pg_temp.change(:'included_date', '2026-08-06', 100, agreed => 0),
            'sex', pg_temp.change(:'included_sex', 'female', 100, agreed => 0)))).revision,
          1::bigint, 'both included values go in together');
select results_eq(format('select birth_date, sex, revision from put_birth_details(%L, %L)', :'joined', jsonb_build_object(
            'birth_date', pg_temp.change(:'joined_edit', null, 200, array[:'included_date']::uuid[]),
            'sex', pg_temp.change(:'included_sex', 'female', 100, agreed => 0))),
          $$values (null::date, 'female', 2::bigint)$$, 'the removal counts, the other included value stays');

-- Included, but someone else set the sex first. The caregiver changes the date before the first reply.
select create_log('Owner', gen_random_uuid(), false) as raced \gset
select put_birth_details(:'raced', jsonb_build_object('sex', pg_temp.change(gen_random_uuid(), 'male', 100)));
select results_eq(format('select birth_date, sex, revision from put_birth_details(%L, %L)', :'raced', jsonb_build_object(
            'birth_date', pg_temp.change(gen_random_uuid(), '2026-08-05', 300, array[gen_random_uuid()]),
            'sex', pg_temp.change(gen_random_uuid(), 'female', 9000, agreed => 0))),
          $$values ('2026-08-05'::date, 'male', 2::bigint)$$, 'a change made in the log counts, an outdated yes does not');
set local request.jwt.claims to :'guest_claims';

prepare bad_sex as select put_birth_details($1, '{"sex":{"id":"00000000-0000-4000-8000-000000000001","value":"other","wall":1,"counter":0}}');
select throws_ok(format('execute bad_sex(%L)', :'log'), '22023', null, 'only female and male');
prepare bad_date as select put_birth_details($1, jsonb_build_object('birth_date', jsonb_build_object(
  'id', gen_random_uuid(), 'value', to_char(now() + interval '3 days', 'YYYY-MM-DD'), 'wall', 1, 'counter', 0)));
select throws_ok(format('execute bad_date(%L)', :'log'), '22023', null, 'no birth date in the future');

set local request.jwt.claims to :'stranger_claims';
select is_empty('select * from birth_details', 'strangers read nothing');
prepare put as select put_birth_details($1, '{}');
select throws_ok(format('execute put(%L)', :'log'), '42501', null, 'strangers write nothing');
reset role;
update members set status = 'pending' where log_id = :'log' and user_id = :'guest';
set local role authenticated;
set local request.jwt.claims to :'guest_claims';
select is_empty('select * from birth_details', 'a waiting member reads nothing');
select throws_ok(format('execute put(%L)', :'log'), '42501', null, 'a waiting member writes nothing');

set local request.jwt.claims to :'owner_claims';
select isnt_empty(format('select * from birth_details where log_id = %L', :'log'), 'the owner still reads');
select end_sharing(:'log', false);
select is_empty(format('select * from birth_details where log_id = %L', :'log'), 'nobody reads after sharing ended');
select throws_ok(format('execute put(%L)', :'log'), '42501', null, 'nobody writes after sharing ended');
reset role;
delete from logs where id = :'log';
select is_empty(format('select * from birth_details where log_id = %L', :'log'), 'the row goes with the log');

select * from finish();
rollback;
