begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- Generate the same client requests for both roles. Invalid default rows must
-- fail on permissions, not on a constraint after table access was granted.
create temporary view denied_operations as
select relation, op, format(template, relation, col) as statement
from (values ('logs', 'practice'), ('members', 'status'), ('events', 'type'),
             ('summary', 'hlc_c'), ('birth_details', 'sex'), ('devices', 'apns_token'), ('activity_tokens', 'token'),
             ('invites', 'expires_at'), ('push_jobs', 'state'), ('push_deliveries', 'state'),
             ('la_sessions', 'state'), ('apns_token_cache', 'jwt'), ('uploads', 'box'), ('widget_boxes', 'box')) t(relation, col)
cross join (values ('select', 'select * from public.%1$I'), ('insert', 'insert into public.%1$I default values'),
                   ('update', 'update public.%1$I set %2$I = %2$I'), ('delete', 'delete from public.%1$I'),
                   ('truncate', 'truncate public.%1$I')) v(op, template);
grant select on denied_operations to anon, authenticated;

set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select throws_ok('select * from membership_private.recovery', '42501', null, 'anon cannot read recovery mappings');
select throws_ok('select * from membership_private.device_recovery', '42501', null, 'anon cannot read device bindings');
select throws_ok(statement, '42501', null, 'anon denied ' || op || ' on ' || relation)
from denied_operations order by relation, op;
select throws_ok(statement, '42501', null, 'anon cannot call ' || rpc)
from (values
    ('is_member', 'select is_member(gen_random_uuid())'),
    ('create_log', 'select create_log(''Guest'', gen_random_uuid(), true)'),
    ('create_invite', 'select create_invite(gen_random_uuid(), true)'),
    ('accept_invite', 'select accept_invite(''synthetic'', ''Guest'', gen_random_uuid(), true)'),
    ('invite_member_name', 'select invite_member_name(''synthetic'', true)'),
    ('membership_status', 'select membership_status(gen_random_uuid(), true)'),
    ('account_logs', 'select account_logs(true)'),
    ('return_to_log', 'select return_to_log(gen_random_uuid(), gen_random_uuid(), true)'),
    ('members_on_several_devices', 'select members_on_several_devices(gen_random_uuid(), true)'),
    ('approve_member', 'select approve_member(gen_random_uuid(), gen_random_uuid())'),
    ('put_summary', 'select put_summary(gen_random_uuid(), ''{}'', 1, 0)'),
    ('put_birth_details', 'select put_birth_details(gen_random_uuid(), ''{}'')'),
    ('add_events', 'select add_events(gen_random_uuid(), array[''{}''], null, ''{}'', 1, 0)'),
    ('register_widget_key', 'select register_widget_key(gen_random_uuid(), sha256(''synthetic''::bytea))')
) t(rpc, statement);

reset role;
insert into auth.users(id) values ('00000000-0000-4000-8000-000000000001');
set local role authenticated;
set local request.jwt.claims to '{"role":"authenticated"}';
select throws_ok('select create_log(''Guest'', gen_random_uuid(), false)', '42501', null,
                 'authenticated role without user ID cannot create a log');
set local request.jwt.claims to '{"sub":"00000000-0000-4000-8000-000000000001","role":"authenticated"}';
select throws_ok('select * from membership_private.recovery', '42501', null,
                 'authenticated clients cannot read recovery mappings directly');
select throws_ok('select * from membership_private.device_recovery', '42501', null,
                 'authenticated clients cannot read device bindings directly');
select throws_ok('select create_log(''Guest'', gen_random_uuid(), true)', '42501', null,
                 'account without a linked Apple identity cannot create a log');
select throws_ok('select accept_invite(''synthetic'', ''Guest'', gen_random_uuid(), true)', '42501', null,
                 'account without a linked Apple identity cannot accept invites');
select throws_ok('select invite_member_name(''synthetic'', true)', '42501', null,
                 'account without a linked Apple identity cannot preview invites');
select throws_ok(statement, '42501', null, 'authenticated denied ' || op || ' on ' || relation)
from denied_operations
where relation in ('invites', 'push_jobs', 'push_deliveries', 'la_sessions', 'apns_token_cache', 'uploads', 'widget_boxes')
   or op = 'truncate'
   or (relation = 'logs' and op in ('insert', 'update'))
   or (relation = 'members' and op in ('insert', 'update'))
   or (relation = 'events' and op in ('insert', 'update', 'delete'))
   or (relation = 'birth_details' and op in ('insert', 'update', 'delete'))
   or (relation = 'summary' and op in ('insert', 'update', 'delete'))
order by relation, op;

select * from finish();
rollback;
