begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- Encrypted logs, before the switch: nobody calls or reads anything new, the Edge Functions neither.
create temporary table new_functions as select p.oid::regprocedure as name from pg_proc p
  where (p.pronamespace = 'public'::regnamespace and p.proname in ('start_log', 'look_at_invite', 'join_log', 'my_logs',
      'my_log_by_nonce', 'log_status', 'log_people', 'add_upload', 'put_widget_box', 'read_widget_box'))
    or (p.pronamespace = 'membership_private'::regnamespace and p.proname in ('check_box', 'in_encrypted_log', 'own_log',
      'lock_caregiver', 'bind_phone', 'lock_uploads', 'store_widget_box', 'lock_at_once'));
select is((select count(*) from new_functions), 18::bigint, 'all new functions are looked at');
select ok(not has_function_privilege(who, name, 'execute'), who || ' cannot call ' || name)
from new_functions, unnest(array['anon', 'authenticated', 'service_role']) who;
select ok(not has_table_privilege(who, name, 'select, insert, update, delete, truncate') and not has_any_column_privilege(who, name, 'select, insert, update'),
          who || ' cannot touch ' || name)
from unnest(array['uploads', 'widget_boxes', 'membership_private.caregivers']) name, unnest(array['anon', 'authenticated', 'service_role']) who;
select ok(not has_column_privilege(who, 'logs', 'key_check', 'insert, update') and not has_column_privilege(who, 'members', 'name_box', 'insert, update'),
          who || ' cannot make a log an encrypted one')
from unnest(array['anon', 'authenticated', 'service_role']) who;

select * from finish();
rollback;
