-- Keep the original single-device table intact. Mirror create_log and any
-- in-flight legacy writer before copying existing bindings.
create table membership_private.device_recovery (
  log_id uuid not null,
  user_id uuid not null,
  nonce_hash bytea not null,
  practice boolean not null,
  unique (user_id, practice, nonce_hash),
  foreign key (log_id, user_id) references public.members(log_id, user_id) on delete cascade
);
create index device_recovery_member on membership_private.device_recovery(log_id, user_id);
alter table membership_private.device_recovery enable row level security;
revoke all on membership_private.device_recovery from public, anon, authenticated;

create function membership_private.mirror_recovery() returns trigger
language plpgsql set search_path = '' as $$
begin
  insert into membership_private.device_recovery(log_id, user_id, nonce_hash, practice)
    values (new.log_id, new.user_id, new.nonce_hash, new.practice);
  return new;
end;
$$;
revoke all on function membership_private.mirror_recovery() from public, anon, authenticated;
create trigger mirror_recovery after insert on membership_private.recovery
  for each row execute function membership_private.mirror_recovery();
insert into membership_private.device_recovery(log_id, user_id, nonce_hash, practice)
  select log_id, user_id, nonce_hash, practice from membership_private.recovery;

create or replace function public.membership_for_caregiver(caregiver_id uuid, practice boolean)
returns table(log_id uuid, join_id uuid)
language sql stable security definer set search_path = '' as $$
  select m.log_id, m.caregiver_id from membership_private.device_recovery r
    join public.members m using (log_id, user_id) join public.logs l on l.id = m.log_id
    where r.user_id = auth.uid() and r.nonce_hash = sha256(uuid_send($1))
      and r.practice = $2 and l.practice = $2;
$$;

create function public.invite_member_name(code text, practice boolean) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
begin
  if not exists (select from auth.identities i where i.user_id = caller and i.provider = 'apple') then
    raise exception 'Sign in with Apple required' using errcode = '42501';
  end if;
  return (
    select m.display_name from public.invites i
      join public.logs l on l.id = i.log_id
      join public.members m on m.log_id = l.id and m.user_id = caller
      where i.code_hash = sha256(convert_to($1, 'UTF8')) and l.practice = $2
        and i.expires_at > clock_timestamp() and i.consumed_by is null
  );
end;
$$;
revoke all on function public.invite_member_name(text, boolean) from public, anon, authenticated;
grant execute on function public.invite_member_name(text, boolean) to authenticated;

create or replace function public.accept_invite(code text, display_name text, caregiver_id uuid, practice boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  invite public.invites%rowtype;
  trimmed text;
begin
  if not exists (select from auth.identities i where i.user_id = caller and i.provider = 'apple') then
    raise exception 'Sign in with Apple required' using errcode = '42501';
  end if;
  select i.* into invite from public.invites i
    where i.code_hash = sha256(convert_to($1, 'UTF8')) for update;
  if not found or invite.consumed_by is not null or invite.expires_at <= clock_timestamp()
    or not exists (select from public.logs l where l.id = invite.log_id and l.practice = $4) then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;

  perform from public.members m where m.log_id = invite.log_id and m.user_id = caller for key share;
  if not found then
    trimmed := regexp_replace($2, '^[[:space:]]+|[[:space:]]+$', '', 'g');
    if trimmed is null or length(trimmed) not between 1 and 40 then
      raise exception 'Invalid name' using errcode = '22004';
    end if;
    insert into public.members(log_id, user_id, caregiver_id, display_name, role, status)
      values (invite.log_id, caller, gen_random_uuid(), trimmed, 'member', 'active')
      on conflict (log_id, user_id) do nothing;
  end if;

  insert into membership_private.device_recovery(log_id, user_id, nonce_hash, practice)
    values (invite.log_id, caller, sha256(uuid_send($3)), $4)
    on conflict do nothing;
  if not found and not exists (
    select from membership_private.device_recovery r where r.log_id = invite.log_id
      and r.user_id = caller and r.practice = $4 and r.nonce_hash = sha256(uuid_send($3))
  ) then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;
  update public.invites set consumed_by = caller where id = invite.id;
  return invite.log_id;
end;
$$;

update public.members set status = 'active' where status = 'pending';
