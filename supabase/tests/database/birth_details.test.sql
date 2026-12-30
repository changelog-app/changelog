begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as guest, gen_random_uuid() as stranger,
       gen_random_uuid() as first, gen_random_uuid() as second, gen_random_uuid() as removal,
       gen_random_uuid() as other_removal, gen_random_uuid() as sex_change \gset
insert into auth.users(id) select unnest(array[:'owner', :'guest', :'stranger']::uuid[]);
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id)
from auth.users where id in (:'owner', :'guest', :'stranger');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'guest', 'role', 'authenticated')::text as guest_claims,
       json_build_object('sub', :'stranger', 'role', 'authenticated')::text as stranger_claims \gset

create function pg_temp.change(id uuid, value text, wall bigint, seen uuid default null) returns jsonb
language sql as $$
  select jsonb_build_object('id', id, 'value', value, 'wall', wall, 'counter', 0, 'seen', seen);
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
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'first', '2026-08-06', 100)), 0)).revision,
          1::bigint, 'the first value is taken while the agreed state still holds');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'first', '2026-08-06', 100)))).revision,
          1::bigint, 'the same change again does nothing');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'second', '2026-08-08', 900)), 0)).birth_date,
          '2026-08-06'::date, 'an answer given for another state changes nothing');

set local request.jwt.claims to :'guest_claims';
select is((select birth_date from birth_details), '2026-08-06'::date, 'members read the row');
select is((put_birth_details(:'log', jsonb_build_object('sex', pg_temp.change(:'sex_change', 'female', 50)))).birth_date,
          '2026-08-06'::date, 'the other field stays');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'second', '2026-08-05', 90)))).birth_date,
          '2026-08-06'::date, 'an older value loses');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'second', '2026-08-07', 110)))).birth_date,
          '2026-08-07'::date, 'a later value wins');

select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'removal', null, 10)))).birth_date,
          null, 'a removal wins over a value, even with an older clock');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(gen_random_uuid(), '2026-08-01', 5000)))).birth_date,
          null, 'a phone that never saw the removal cannot undo it');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(gen_random_uuid(), '2026-08-01', 5000, :'other_removal')))).birth_date,
          null, 'another removal does not count');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'other_removal', null, 6000)))).birth_date_id,
          :'removal'::uuid, 'the first of two removals stays');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(gen_random_uuid(), '2026-08-01', 20, :'removal')))).birth_date,
          '2026-08-01'::date, 'a phone that saw the removal can set a value again');
select is((put_birth_details(:'log', jsonb_build_object('birth_date', pg_temp.change(:'removal', null, 9000)))).birth_date,
          '2026-08-01'::date, 'that removal arriving late does not win again');
select is((select sex from birth_details), 'female', 'sex survived every birth date change');
select ok((put_birth_details(:'log', jsonb_build_object('sex', pg_temp.change(gen_random_uuid(), 'male', 9000000000000000)))).sex_wall
          <= floor(extract(epoch from clock_timestamp()) * 1000), 'a clock in the future is cut to the server time');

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
select isnt_empty('select * from birth_details', 'the owner still reads');
select end_sharing(:'log', false);
select is_empty('select * from birth_details', 'nobody reads after sharing ended');
select throws_ok(format('execute put(%L)', :'log'), '42501', null, 'nobody writes after sharing ended');
reset role;
delete from logs where id = :'log';
select is_empty('select * from birth_details', 'the row goes with the log');

select * from finish();
rollback;
