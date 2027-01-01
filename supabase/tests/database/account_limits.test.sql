begin;
\ir ../encrypted_log.psql
-- Limits per account beside the ones for uploads (encrypted_uploads.test.sql).

\set phone '30000000-0000-4000-8000-000000000001'
select pg_temp.share(:'log');
select caregiver_id as anna_id from members where user_id = :'anna' \gset
select caregiver_id as ben_id from members where user_id = :'ben' \gset

-- Phones: the ones no push reaches make room first.
set local role authenticated;
select pg_temp.sign_in(:'ben');
select register_push_device(:'phone', :'log', 'aa', :'ben_id');
select pg_temp.sign_in(:'anna');
select register_push_device(gen_random_uuid(), :'log', case when n > 10 then 'aa' end, :'anna_id') from generate_series(1, 45) n;
select is((select count(*) from devices), 40::bigint, 'an account has up to 40 phones');
select is((select count(*) from devices where apns_token is null), 5::bigint, 'phones without a token went first');
select id as known from devices limit 1 \gset
select lives_ok(format('select register_push_device(%L, %L, ''bb'', %L)', :'known', :'log', :'anna_id'), 'a known phone registers again');
select is((select count(*) from devices), 40::bigint, 'and nobody leaves for it');
select throws_ok(statement, '54000', null, 'too long: ' || what) from (values
  ('a token', format('update devices set apns_token = repeat(''a'', 2049) where id = %L', :'known')),
  ('a widget''s', format('update devices set widget_token = repeat(''a'', 2049) where id = %L', :'known')),
  ('the one that starts timers', format('update devices set pts_token = repeat(''a'', 2049) where id = %L', :'known')),
  ('a timer''s', format('insert into activity_tokens values (%L, gen_random_uuid(), repeat(''a'', 2049))', :'known'))) t(what, statement);
insert into activity_tokens select :'known', gen_random_uuid(), 'aa' from generate_series(1, 50);
select throws_ok(format('insert into activity_tokens values (%L, gen_random_uuid(), ''aa'')', :'known'), '54000', null, 'a phone has up to 50 timers');
select pg_temp.sign_in(:'ben');
select is((select count(*) from devices), 1::bigint, 'another account keeps its phone');
reset role;
alter table devices disable trigger limit_size;
update devices set apns_token = repeat('a', 5000) where id = :'phone';
alter table devices enable trigger limit_size;
select lives_ok(format('update devices set bg_dirty = true where id = %L', :'phone'), 'a stored row over a limit still works');

-- Codes: a new one replaces the oldest unused one.
set local role authenticated;
select pg_temp.sign_in(:'anna');
create temporary table codes as select n, pg_temp.code(:'log') as code from generate_series(1, 25) n;
grant select on codes to postgres;
reset role;
select is((select count(*) from invites where consumed_by is null), 20::bigint, 'a log has up to 20 unused codes');
select is((select count(*) from invites where consumed_by is not null), 1::bigint, 'used ones stay');
set local role authenticated;
select code as newest from codes where n = 25 \gset
select is(look_at_invite(:'newest')->>'log_id', :'log', 'the newest works');
select lives_ok(format('delete from logs where id = %L', :'log'), 'a log with members and unused codes can be deleted');

-- Logs. Readable ones that ended count until their rows go.
reset role;
alter table logs disable trigger closed;
insert into logs(owner_id, ended_at) select :'anna', now() from generate_series(1, 48);
alter table logs enable trigger closed;
set local role authenticated;
create function pg_temp.start() returns jsonb language sql as $$
  select public.start_log(gen_random_uuid(), sha256('key'), pg_temp.box(285), gen_random_uuid()) $$;
select lives_ok('select pg_temp.start()', 'log 49');
select pg_temp.start()->>'log_id' as last \gset
select throws_ok('select pg_temp.start()', '54000', null, 'an account owns up to 50');
delete from logs where id = :'last';
select lives_ok('select pg_temp.start()', 'room again once one is deleted');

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
