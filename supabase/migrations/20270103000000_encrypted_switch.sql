-- The server step of the switch to encrypted shared logs (ADR 0028, "The switch", step 2). The CLI runs this file in one
-- transaction: another session sees all of it or nothing.
--
-- It takes no row away. Readable logs end and their rows stay, out of reach for every app, until the migration that
-- deletes them 30 days after this one. Delete account still works.

-- Whatever is on its way comes first, or finds everything below done. Policies and triggers need these locks anyway.
do $$ begin
  perform membership_private.lock_at_once('public.logs', 'public.members', 'public.events', 'public.summary', 'public.birth_details');
end $$;

-- 1. End every readable log the way End sharing does.
update public.logs set ended_at = clock_timestamp() where key_check is null and ended_at is null;
update public.members m set status = 'pending' from public.logs l
  where l.id = m.log_id and l.key_check is null and m.status = 'active';
-- 16 random bytes never match the 32 of a nonce.
update membership_private.recovery r set nonce_hash = uuid_send(gen_random_uuid()) from public.logs l
  where l.id = r.log_id and l.key_check is null and octet_length(r.nonce_hash) = 32;
update membership_private.device_recovery r set nonce_hash = uuid_send(gen_random_uuid()) from public.logs l
  where l.id = r.log_id and l.key_check is null and octet_length(r.nonce_hash) = 32;
update public.invites i set expires_at = l.ended_at from public.logs l
  where l.id = i.log_id and l.key_check is null and i.consumed_by is null and i.expires_at > l.ended_at;

-- 2. Each account keeps the caregiver ID of the readable log it came to last, so that its entries stay its own.
insert into membership_private.caregivers(user_id, caregiver_id)
  select distinct on (m.user_id) m.user_id, m.caregiver_id
    from public.members m join public.logs l on l.id = m.log_id
    where l.key_check is null and not l.practice
    order by m.user_id, m.created_at desc, l.created_at desc, l.id
  on conflict do nothing;

-- 3. Close the readable way.
-- Three questions of older apps get an answer they know: no log, removed. They never hear of an encrypted log.
create or replace function public.membership_for_caregiver(caregiver_id uuid, practice boolean)
returns table(log_id uuid, join_id uuid)
language sql stable security definer set search_path = '' as $$
  select null::uuid, null::uuid where false;
$$;
create or replace function public.membership_status(log_id uuid, practice boolean) returns text
language sql stable security definer set search_path = '' as $$
  select 'removed';
$$;
create or replace function public.account_logs(practice boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  return jsonb_build_object('logs', '[]'::jsonb, 'was_in_log', exists (
    select from public.logs l where l.key_check is null and l.practice = $1 and (
      exists (select from public.members m where m.log_id = l.id and m.user_id = caller)
      or exists (select from public.invites i where i.log_id = l.id and i.consumed_by = caller))));
end;
$$;
revoke execute on function public.create_log(text, uuid, boolean), public.accept_invite(text, text, uuid, boolean),
  public.invite_member_name(text, boolean), public.approve_member(uuid, uuid), public.end_sharing(uuid, boolean),
  public.log_roster(uuid, boolean), public.add_events(uuid, text[], uuid, jsonb, bigint, integer),
  public.put_summary(uuid, jsonb, bigint, integer), public.put_birth_details(uuid, jsonb) from authenticated;
revoke insert (log_id, line) on public.events from authenticated;
revoke update (display_name) on public.members from authenticated;

-- A request that got past its checks before this can still wait for a table. It ends here.
create function membership_private.closed() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'Sharing ended' using errcode = '42501';
end;
$$;
revoke all on function membership_private.closed() from public, anon, authenticated, service_role;
create trigger closed before insert or update on public.events
  for each row execute function membership_private.closed();
create trigger closed before insert or update on public.summary
  for each row execute function membership_private.closed();
create trigger closed before insert or update on public.birth_details
  for each row execute function membership_private.closed();
create trigger closed before insert or update of display_name on public.members
  for each row when (new.name_box is null) execute function membership_private.closed();
create trigger closed before insert on public.logs
  for each row when (new.key_check is null) execute function membership_private.closed();

-- What is left of a readable log can't be read or deleted, by its owner neither. A name box means an encrypted log.
alter policy owner_read on public.logs using (owner_id = auth.uid() and key_check is not null);
alter policy owner_delete on public.logs using (owner_id = auth.uid() and key_check is not null);
alter policy member_read on public.members
  using (name_box is not null and (user_id = auth.uid() or public.is_member(log_id)));
alter policy leave_or_remove on public.members using (name_box is not null and role = 'member' and (
  user_id = auth.uid() or exists (select from public.logs l where l.id = log_id and l.owner_id = auth.uid())));

-- 4. Open the new way.
grant execute on function public.start_log(uuid, bytea, bytea, uuid), public.look_at_invite(text),
  public.join_log(text, bytea, uuid), public.my_logs(), public.my_log_by_nonce(uuid), public.log_status(uuid),
  public.log_people(uuid), public.add_upload(uuid, uuid, bytea, uuid, bytea),
  public.put_widget_box(uuid, uuid, bytea) to authenticated;
grant execute on function public.read_widget_box(bytea) to service_role;
grant select (log_id, id, box, created_at) on public.uploads to authenticated;
alter publication supabase_realtime add table public.uploads;
