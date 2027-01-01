begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- Who may reach what, read from the database itself. Anything new fails here until this list has it.
-- Names outside `public` carry their schema. Supabase's own schemas count only for policies; graphql_public, which
-- its API serves too, for everything but the function that comes with it.
create temporary view app_schemas as
select oid, nspname, case nspname when 'public' then '' else nspname || '.' end as prefix,
       nspname in ('storage', 'realtime', 'graphql_public') as platform, nspname in ('storage', 'realtime') as closed
from pg_namespace where nspname !~ '^pg_' and nspname not in ('information_schema', '_analytics', '_realtime',
  '_supavisor', 'auth', 'cron', 'extensions', 'graphql', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks',
  'pgtle', 'supabase_functions', 'supabase_migrations', 'vault');
create temporary view client_roles as
select 0::oid as oid, 'everyone' as name
union all select oid, rolname::text from pg_roles where rolname in ('anon', 'authenticated');

create temporary view access as
select 'policy' as kind, format('%s%s.%s: %s to %s', s.prefix, tablename, policyname, lower(cmd), array_to_string(roles, ', ')) as name,
       case permissive when 'RESTRICTIVE' then 'restrictive ' else '' end ||
       regexp_replace(concat_ws(' with check ', qual, with_check), '\s+', ' ', 'g') as detail
from pg_policies join app_schemas s on s.oid = schemaname::regnamespace
union all
select 'table', r.name || ' ' || s.prefix || c.relname, string_agg(p.privilege, ', ' order by p.privilege)
from pg_class c join app_schemas s on s.oid = c.relnamespace and not s.closed
cross join lateral (
  select grantee, lower(privilege_type) as privilege
    from aclexplode(coalesce(c.relacl, acldefault(case c.relkind when 'S' then 's' else 'r' end::"char", c.relowner)))
  union all
  select x.grantee, format('%s(%s)', lower(x.privilege_type), a.attname)
    from pg_attribute a cross join aclexplode(a.attacl) x where a.attrelid = c.oid and not a.attisdropped
) p join client_roles r on r.oid = p.grantee
where c.relkind in ('r', 'p', 'v', 'm', 'f', 'S') group by 2
union all
select 'function', r.name || ' ' || p.oid::regprocedure, case when p.prosecdef then 'as owner' else 'as caller' end
from pg_proc p join app_schemas s on s.oid = p.pronamespace and not s.closed
  and p.oid is distinct from to_regprocedure('graphql_public.graphql(text,text,jsonb,jsonb)')
cross join aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) x join client_roles r on r.oid = x.grantee
union all
select 'role', r.name || ' in ' || m.roleid::regrole, null from pg_auth_members m join client_roles r on r.oid = m.member
union all
select 'role', rolname || ' past row rules', null from pg_roles
where rolname in ('anon', 'authenticated') and (rolsuper or rolbypassrls)
union all
select 'live updates', s.prefix || t.tablename, concat_ws(', ', case when p.pubinsert then 'insert' end,
       case when p.pubupdate then 'update' end, case when p.pubdelete then 'delete' end, case when p.pubtruncate then 'truncate' end)
from pg_publication_tables t join pg_publication p using (pubname) join app_schemas s on s.oid = t.schemaname::regnamespace
where pubname = 'supabase_realtime'
union all
select 'table without row rules', s.prefix || c.relname, null from pg_class c join app_schemas s on s.oid = c.relnamespace
where s.nspname in ('public', 'graphql_public') and c.relkind in ('r', 'p') and not c.relrowsecurity
union all
select 'owner function without a fixed search path', p.oid::regprocedure::text, null
from pg_proc p join app_schemas s on s.oid = p.pronamespace and not s.closed
where p.prosecdef and not coalesce(p.proconfig, '{}') @> array['search_path=""']
union all
select 'open schema', r.name || ' ' || s.nspname, p.privilege from app_schemas s join client_roles r on r.oid <> 0
cross join (values ('usage'), ('create')) p(privilege)
where has_schema_privilege(r.oid, s.oid, p.privilege) and (not s.platform or p.privilege = 'create');

create temporary table allowed(kind text, name text, detail text);
insert into allowed values
  ('policy', 'activity_tokens.own_token: all to authenticated',
   '(EXISTS ( SELECT 1 FROM devices d WHERE ((d.id = activity_tokens.device_id) AND (d.user_id = auth.uid()))))'),
  ('policy', 'birth_details.member_read: select to authenticated', 'is_member(log_id)'),
  ('policy', 'devices.own_device: all to authenticated',
   '(user_id = auth.uid()) with check ((user_id = auth.uid()) AND is_member(log_id))'),
  ('policy', 'events.member_append: insert to authenticated', '(is_member(log_id) AND (created_by = auth.uid()))'),
  ('policy', 'events.member_read: select to authenticated', 'is_member(log_id)'),
  ('policy', 'logs.member_read: select to authenticated', 'is_member(id)'),
  ('policy', 'logs.owner_delete: delete to authenticated', '(owner_id = auth.uid())'),
  ('policy', 'logs.owner_read: select to authenticated', '(owner_id = auth.uid())'),
  ('policy', 'members.leave_or_remove: delete to authenticated',
   '((role = ''member''::text) AND ((user_id = auth.uid()) OR (EXISTS ( SELECT 1 FROM logs l WHERE ((l.id = members.log_id) AND (l.owner_id = auth.uid()))))))'),
  ('policy', 'members.member_read: select to authenticated', '((user_id = auth.uid()) OR is_member(log_id))'),
  ('policy', 'members.own_name: update to authenticated', '(user_id = auth.uid()) with check (user_id = auth.uid())'),
  ('policy', 'summary.member_read: select to authenticated', 'is_member(log_id)'),
  ('policy', 'uploads.member_read: select to authenticated', 'is_member(log_id)'),
  ('table', 'authenticated activity_tokens',
   'delete, insert(device_id), insert(session_id), insert(token), select, update(token)'),
  ('table', 'authenticated birth_details', 'select'),
  ('table', 'authenticated devices',
   'delete, insert(apns_token), insert(id), insert(log_id), insert(pts_token), insert(user_id), insert(widget_token), '
   || 'select, update(apns_token), update(pts_token), update(widget_token)'),
  ('table', 'authenticated events', 'insert(line), insert(log_id), select'),
  ('table', 'authenticated logs', 'delete, select'),
  ('table', 'authenticated members', 'delete, select, update(display_name)'),
  ('table', 'authenticated summary', 'select'),
  ('open schema', 'anon public', 'usage'),
  ('open schema', 'authenticated public', 'usage'),
  ('live updates', 'birth_details', 'insert, update'),
  ('live updates', 'events', 'insert, update');
insert into allowed select 'function', 'authenticated ' || name, 'as owner' from unnest(array[
  'accept_invite(text,text,uuid,boolean)', 'account_logs(boolean)', 'approve_member(uuid,uuid)',
  'create_invite(uuid,boolean)', 'create_log(text,uuid,boolean)', 'end_sharing(uuid,boolean)',
  'invite_member_name(text,boolean)', 'is_member(uuid)', 'log_roster(uuid,boolean)',
  'members_on_several_devices(uuid,boolean)', 'membership_for_caregiver(uuid,boolean)',
  'membership_status(uuid,boolean)', 'put_birth_details(uuid,jsonb)', 'put_summary(uuid,jsonb,bigint,integer)',
  'register_push_device(uuid,uuid,text,uuid)', 'register_timer_token(uuid,uuid,uuid,text,uuid)',
  'register_widget_key(uuid,bytea)', 'return_to_log(uuid,uuid,boolean)',
  'update_timer_token(uuid,uuid,uuid,text,uuid)']) name;
insert into allowed select 'function', 'authenticated ' || name, 'as caller' from unnest(array[
  'add_events(uuid,text[],uuid,jsonb,bigint,integer)',
  'register_push_device_with_widget_key(uuid,uuid,text,uuid,bytea)']) name;

select set_eq('select * from access', 'select * from allowed', 'clients reach what the list says, nothing else');

-- The list notices these. Each runs and is taken back.
create function pg_temp.noticed(change text) returns text language plpgsql as $$
begin
  execute change;
  raise exception using errcode = 'ZZ001', message = coalesce((
    select string_agg(distinct kind, ', ') from (select * from access except select * from allowed) new), 'nothing');
exception when sqlstate 'ZZ001' then
  return sqlerrm;
end;
$$;
select is(pg_temp.noticed(change), expected, 'noticed: ' || change) from (values
  ('select 1', 'nothing'),
  ('create table access_sample(id uuid); revoke all on access_sample from anon, authenticated', 'table without row rules'),
  ('create table access_sample(id uuid); alter table access_sample enable row level security; grant select on access_sample to anon', 'table'),
  ('create view access_sample as select * from events; grant select on access_sample to authenticated', 'table'),
  ('alter table events disable row level security', 'table without row rules'),
  ('create policy access_sample on events for select to authenticated using (true)', 'policy'),
  ('alter policy member_read on events using (true)', 'policy'),
  ('grant update on events to authenticated', 'table'),
  ('create function access_sample() returns int language sql security definer set search_path = '''' as ''select 1''', 'function'),
  ('alter function add_events(uuid,text[],uuid,jsonb,bigint,integer) security definer', 'function'),
  ('alter function create_invite(uuid,boolean) reset search_path', 'owner function without a fixed search path'),
  ('drop policy member_read on events; create policy member_read on events as restrictive for select to authenticated '
   || 'using (is_member(log_id))', 'policy'),
  ('grant usage on schema push_private to authenticated', 'open schema'),
  ('grant create on schema public to authenticated', 'open schema'),
  ('create schema _access_sample; grant usage on schema _access_sample to anon', 'open schema'),
  ('grant select on push_private.marks to authenticated', 'table'),
  ('grant execute on function membership_private.apple_caller() to authenticated', 'function'),
  ('create role access_sample; grant access_sample to authenticated', 'role'),
  ('alter publication supabase_realtime add table members', 'live updates'),
  ('alter publication supabase_realtime set (publish = ''insert'')', 'live updates')
) t(change, expected);

-- What the switch to encrypted logs opens and closes. Its migration brings this into the list above.
\ir ../encrypted_switch.psql
create temporary table opened(kind text, name text, detail text);
insert into opened values
  ('policy', 'logs.owner_delete: delete to authenticated', '((owner_id = auth.uid()) AND (key_check IS NOT NULL))'),
  ('policy', 'logs.owner_read: select to authenticated', '((owner_id = auth.uid()) AND (key_check IS NOT NULL))'),
  ('policy', 'members.leave_or_remove: delete to authenticated',
   '((name_box IS NOT NULL) AND (role = ''member''::text) AND ((user_id = auth.uid()) OR (EXISTS ( SELECT FROM logs l WHERE ((l.id = members.log_id) AND (l.owner_id = auth.uid()))))))'),
  ('policy', 'members.member_read: select to authenticated',
   '((name_box IS NOT NULL) AND ((user_id = auth.uid()) OR is_member(log_id)))'),
  ('table', 'authenticated events', 'select'),
  ('table', 'authenticated members', 'delete, select'),
  ('table', 'authenticated uploads', 'select(box), select(created_at), select(id), select(log_id)'),
  ('live updates', 'uploads', 'insert, update');
insert into opened select 'function', 'authenticated ' || name, 'as owner' from unnest(array[
  'add_upload(uuid,uuid,bytea,uuid,bytea)', 'join_log(text,bytea,uuid)', 'log_people(uuid)', 'log_status(uuid)',
  'look_at_invite(text)', 'my_log_by_nonce(uuid)', 'my_logs()', 'put_widget_box(uuid,uuid,bytea)',
  'start_log(uuid,bytea,bytea,uuid)']) name;
create temporary table closed(name text);
insert into closed select 'authenticated ' || name from unnest(array[
  'accept_invite(text,text,uuid,boolean)', 'add_events(uuid,text[],uuid,jsonb,bigint,integer)',
  'approve_member(uuid,uuid)', 'create_log(text,uuid,boolean)', 'end_sharing(uuid,boolean)',
  'invite_member_name(text,boolean)', 'log_roster(uuid,boolean)', 'put_birth_details(uuid,jsonb)',
  'put_summary(uuid,jsonb,bigint,integer)']) name;
select set_eq('select * from access except select * from allowed', 'select * from opened', 'the switch opens this');
select set_eq('select name from (select * from allowed except select * from access) gone where name not in (select name from opened)',
              'select name from closed', 'and closes this');

select * from finish();
rollback;
