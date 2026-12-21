alter table public.logs add column ended_at timestamptz;

-- DELETE ... RETURNING needs SELECT visibility even after the owner stops syncing.
create policy owner_read on public.logs for select to authenticated using (owner_id = auth.uid());

create function public.end_sharing(log_id uuid, practice boolean) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare
  ended timestamptz;
begin
  select l.ended_at into ended from public.logs l
    where l.id = $1 and l.owner_id = auth.uid() and l.practice = $2 for update;
  if not found then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  if ended is not null then
    return ended;
  end if;

  ended := clock_timestamp();
  update public.logs set ended_at = ended where id = $1;
  -- The status constraint admits only active and pending. ended_at makes this final.
  update public.members m set status = 'pending' where m.log_id = $1;
  -- Journals reuse their nonce on restart. Retire both unique bindings with
  -- 16-byte markers that can never match a 32-byte recovery digest.
  update membership_private.recovery r set nonce_hash = uuid_send(gen_random_uuid())
    where r.log_id = $1;
  update membership_private.device_recovery r set nonce_hash = uuid_send(gen_random_uuid())
    where r.log_id = $1;
  update public.invites i set expires_at = ended
    where i.log_id = $1 and i.consumed_by is null and i.expires_at > ended;
  return ended;
end;
$$;
revoke all on function public.end_sharing(uuid, boolean) from public, anon, authenticated;
grant execute on function public.end_sharing(uuid, boolean) to authenticated;

create or replace function public.membership_status(log_id uuid, practice boolean) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select case when m.role = 'owner' then 'owner' else m.status end
    from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = $1 and m.user_id = auth.uid() and l.practice = $2 and l.ended_at is null
  ), 'removed');
$$;

-- Both create_invite overloads reach this guard. Legacy approval must never
-- reactivate a membership after end_sharing.
create function membership_private.require_open_owner(log_id uuid) returns void
language plpgsql set search_path = '' as $$
declare
  ended timestamptz;
begin
  select l.ended_at into ended from public.logs l
    where l.id = $1 and l.owner_id = auth.uid() for share;
  if not found then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  if ended is not null then
    raise exception 'Sharing ended' using errcode = '22023';
  end if;
end;
$$;
revoke all on function membership_private.require_open_owner(uuid) from public, anon, authenticated;

create or replace function public.create_invite(log_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  code text;
begin
  perform membership_private.require_open_owner($1);
  code := encode(extensions.gen_random_bytes(16), 'hex');
  insert into public.invites (log_id, code_hash, expires_at)
    values ($1, sha256(convert_to(code, 'UTF8')), clock_timestamp() + interval '10 minutes');
  return code;
end;
$$;

create or replace function public.approve_member(log_id uuid, user_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform membership_private.require_open_owner($1);
  update public.members m set status = 'active'
    where m.log_id = $1 and m.user_id = $2 and m.status = 'pending';
  if not found then
    raise exception 'Pending member required' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.invite_member_name(code text, practice boolean) returns text
language plpgsql volatile security definer set search_path = '' as $$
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
        and l.ended_at is null and i.expires_at > clock_timestamp() and i.consumed_by is null
      for share of l
  );
end;
$$;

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
  -- Match end_sharing's lock order: log first, then invite.
  perform from public.logs l join public.invites i on i.log_id = l.id
    where i.code_hash = sha256(convert_to($1, 'UTF8')) and l.practice = $4
      and l.ended_at is null for share of l;
  if not found then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;
  select i.* into invite from public.invites i
    where i.code_hash = sha256(convert_to($1, 'UTF8')) for update;
  if not found or invite.consumed_by is not null or invite.expires_at <= clock_timestamp() then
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
