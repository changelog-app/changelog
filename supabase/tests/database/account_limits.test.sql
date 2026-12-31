begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

\set owner '00000000-0000-4000-8000-000000000001'
\set guest '00000000-0000-4000-8000-000000000002'
\set phone '30000000-0000-4000-8000-000000000001'
insert into auth.users(id) values (:'owner'), (:'guest');
insert into auth.identities(user_id, provider_id, provider, identity_data)
select id, id::text, 'apple', jsonb_build_object('sub', id) from auth.users where id in (:'owner', :'guest');
create function pg_temp.sign_in(id uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', $1, 'role', 'authenticated')::text, true) $$;
create function pg_temp.own_caregiver(log uuid) returns uuid language sql stable as $$
  select caregiver_id from public.members where log_id = log and user_id = auth.uid() $$;
create function pg_temp.line(log uuid, size int default 0) returns text language sql volatile as $$
  select jsonb_build_object('v', 2, 'id', gen_random_uuid(), 'type', 'note', 'at', 100, 'hlc', '[100,0]'::jsonb,
    'by', pg_temp.own_caregiver(log), 'text', repeat('x', size))::text $$;
create function pg_temp.stored(id uuid) returns text language sql security definer as $$
  select rows || ' rows, ' || bytes || ' bytes' from membership_private.stored where user_id = id $$;
create function pg_temp.set_stored(id uuid, rows bigint, bytes bigint) returns void language sql security definer as $$
  update membership_private.stored set rows = $2, bytes = $3 where user_id = id $$;

set local role authenticated;
select pg_temp.sign_in(:'owner');
select create_log('Owner', gen_random_uuid(), false) as log \gset
select create_invite(:'log', false)->>'code' as code \gset
select caregiver_id as own from members where user_id = :'owner' \gset
select pg_temp.sign_in(:'guest');
select accept_invite(:'code', 'Guest', gen_random_uuid(), false) as joined \gset

-- Entries
select pg_temp.sign_in(:'owner');
select pg_temp.line(:'log', 10) as line \gset
select octet_length(:'line') as size \gset
insert into events(log_id, line) values (:'log', :'line');
select is(pg_temp.stored(:'owner'), format('1 rows, %s bytes', :'size'), 'an entry counts for its author');
insert into events(log_id, line) values (:'log', :'line') on conflict do nothing;
select is(pg_temp.stored(:'owner'), format('1 rows, %s bytes', :'size'), 'the same entry again counts once');

select throws_ok(statement, '54000', null, message)
from (values (200000, 0, 'an account at its number of rows adds no entry'), (1, 150000000, 'nor at its size')) t(rows, bytes, message)
cross join lateral (select pg_temp.set_stored(:'owner', rows, bytes)) l
cross join (values (format('insert into events(log_id, line) values (%L, pg_temp.line(%1$L))', :'log'))) i(statement);
select throws_ok(format('select add_events(%L, array[pg_temp.line(%1$L)], null, ''{}'', 1, 0)', :'log'), '54000', null,
                 'nor with a summary');
select is(pg_temp.stored(:'owner'), '1 rows, 150000000 bytes', 'a refused entry does not count');
select is((select line from events), :'line', 'it still reads its entries');
select lives_ok(format('select put_summary(%L, ''{"last_feed_at_ms":1}'', 1, 0)', :'log'), 'and publishes its summary');
select pg_temp.sign_in(:'guest');
select lives_ok(format('insert into events(log_id, line) values (%L, pg_temp.line(%1$L))', :'log'),
                'another member of the log goes on');

-- Phones: the ones no push reaches make room first.
select register_push_device(:'phone', :'log', 'aa', (select caregiver_id from members where user_id = :'guest'));
select pg_temp.sign_in(:'owner');
select register_push_device(gen_random_uuid(), :'log', case when n > 10 then 'aa' end, :'own') from generate_series(1, 45) n;
select is((select count(*) from devices), 40::bigint, 'an account has up to 40 phones');
select is((select count(*) from devices where apns_token is null), 5::bigint, 'phones without a token went first');
select id as known from devices limit 1 \gset
select lives_ok(format('select register_push_device(%L, %L, ''bb'', %L)', :'known', :'log', :'own'), 'a known phone registers again');
select is((select count(*) from devices), 40::bigint, 'and nobody leaves for it');
select throws_ok(format('update devices set widget_token = repeat(''a'', 2049) where id = %L', :'known'), '54000', null,
                 'a token has a limit');
select throws_ok(format('update devices set pts_token = repeat(''a'', 2049) where id = %L', :'known'), '54000', null,
                 'the one that starts timers too');
select throws_ok(format('insert into activity_tokens values (%L, gen_random_uuid(), repeat(''a'', 2049))', :'known'), '54000',
                 null, 'and the one of a timer');
insert into activity_tokens select :'known', gen_random_uuid(), 'aa' from generate_series(1, 50);
select throws_ok(format('insert into activity_tokens values (%L, gen_random_uuid(), ''aa'')', :'known'), '54000', null,
                 'a phone has up to 50 timers');
select pg_temp.sign_in(:'guest');
select is((select count(*) from devices), 1::bigint, 'another account keeps its phone');

-- Other updates of a row that is over a limit already
reset role;
alter table devices disable trigger limit_size;
update devices set apns_token = repeat('a', 5000) where id = :'phone';
alter table devices enable trigger limit_size;
select lives_ok(format('update devices set bg_dirty = true where id = %L', :'phone'), 'a stored row over a limit still works');
set local role authenticated;

-- Birth details
select pg_temp.sign_in(:'owner');
create function pg_temp.sex(seen int) returns jsonb language sql volatile as $$
  select jsonb_build_object('sex', jsonb_build_object('id', gen_random_uuid(), 'value', 'female', 'wall', 1, 'counter', 0,
    'seen', (select coalesce(jsonb_agg(gen_random_uuid()), '[]') from generate_series(1, seen)))) $$;
select throws_ok(format('select put_birth_details(%L, pg_temp.sex(2000))', :'log'), '54000', null, 'the list of changes has a limit');
select lives_ok(format('select put_birth_details(%L, pg_temp.sex(100))', :'log'), 'a long one is fine');

-- Codes: a new one replaces the oldest unused one.
create temporary table codes as select n, create_invite(:'log', false)->>'code' as code from generate_series(1, 25) n;
grant select on codes to postgres;
reset role;
select is((select count(*) from invites where consumed_by is null), 20::bigint, 'a log has up to 20 unused codes');
select is((select count(*) from invites where consumed_by is not null), 1::bigint, 'used codes stay');
set local role authenticated;
select code as newest from codes where n = 25 \gset
select pg_temp.sign_in(:'guest');
select is(invite_member_name(:'newest', false), 'Guest', 'the newest code works');

-- Leaving keeps codes, removal ends them.
delete from members where user_id = :'guest' and log_id = :'log';
select lives_ok(format('select accept_invite(%L, ''Guest'', gen_random_uuid(), false)', :'newest'), 'who left can use a code');
select code as other from codes where n = 24 \gset
select pg_temp.sign_in(:'owner');
delete from members where user_id = :'guest' and log_id = :'log';
select pg_temp.sign_in(:'guest');
select throws_ok(format('select accept_invite(%L, ''Guest'', gen_random_uuid(), false)', :'other'), '22023', null,
                 'removal ends unused codes');

-- Logs, and room again once one is deleted
select pg_temp.sign_in(:'owner');
select create_invite(:'log', false)->>'code' as code \gset
select pg_temp.sign_in(:'guest');
select accept_invite(:'code', 'Guest', gen_random_uuid(), false) as joined \gset
select pg_temp.sign_in(:'owner');
select count(create_log('Owner', gen_random_uuid(), false)) from generate_series(1, 49) \g /dev/null
select throws_ok('select create_log(''Owner'', gen_random_uuid(), false)', '54000', null, 'an account owns up to 50 logs');
select create_invite(:'log', false) \g /dev/null
select pg_temp.set_stored(:'owner', 3, :'size'::bigint + 7);
select lives_ok(format('delete from logs where id = %L', :'log'), 'a log with members and unused codes can be deleted');
select is(pg_temp.stored(:'owner'), '2 rows, 7 bytes', 'its entries count no more');
select is(pg_temp.stored(:'guest'), '0 rows, 0 bytes', 'for no author');
select lives_ok('select create_log(''Owner'', gen_random_uuid(), false)', 'and there is room for a new log');

-- The counter takes any table with an author and a payload.
reset role;
create temporary table boxes(author uuid, box bytea);
create trigger count_stored after insert on boxes referencing new table as changed
  for each statement execute function membership_private.count_stored('author', 'box');
create trigger uncount_stored after delete on boxes referencing old table as changed
  for each statement execute function membership_private.count_stored('author', 'box');
insert into boxes select :'guest', decode(repeat('00', 524288), 'hex') from generate_series(1, 2);
select is(pg_temp.stored(:'guest'), '2 rows, 1048576 bytes', 'boxes count in full');
select pg_temp.set_stored(:'guest', 286, 286 * 524288);
select throws_ok(format('insert into boxes select %L, decode(repeat(''00'', 524288), ''hex'')', :'guest'), '54000', null,
                 'and reach the limit');
delete from boxes;
select is(pg_temp.stored(:'guest'), '284 rows, 148897792 bytes', 'deleted ones free it');
set local role authenticated;
select id as log from logs limit 1 \gset
select count(return_to_log(:'log', gen_random_uuid(), false)) from generate_series(1, 199) \g /dev/null
select throws_ok(format('select return_to_log(%L, gen_random_uuid(), false)', :'log'), '54000', null,
                 'a member returns on up to 200 phones');

-- History of scheduled jobs
reset role;
insert into cron.job_run_details(jobid, runid, username, status, start_time, end_time) values
  (1, -1, current_user, 'succeeded', now() - interval '8 days', now() - interval '8 days'),
  (1, -2, current_user, 'failed', now() - interval '8 days', null),
  (1, -3, current_user, 'succeeded', now() - interval '6 days', now() - interval '6 days');
select command as clean from cron.job where jobname = 'clean-job-history' \gset
:clean;
select results_eq('select runid from cron.job_run_details where runid < 0', array[-3::bigint], 'job history goes back a week');

select * from finish();
rollback;
