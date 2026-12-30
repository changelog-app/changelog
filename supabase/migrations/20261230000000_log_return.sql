-- An active member's session can already read the log. These functions only find it and register a phone without a code.

create function membership_private.apple_caller() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
begin
  if caller is null or not exists (
    select from auth.identities i where i.user_id = caller and i.provider = 'apple'
  ) then
    raise exception 'Sign in with Apple required' using errcode = '42501';
  end if;
  return caller;
end;
$$;
revoke all on function membership_private.apple_caller() from public, anon, authenticated;

create function public.account_logs(practice boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  return jsonb_build_object(
    'logs', coalesce((
      select jsonb_agg(jsonb_build_object(
          'log_id', l.id, 'join_id', m.caregiver_id,
          'started_at_ms', floor(extract(epoch from l.created_at) * 1000)::bigint,
          'others', coalesce((
            select jsonb_agg(o.display_name order by o.role = 'owner' desc, o.created_at, o.user_id)
            from public.members o
            where o.log_id = l.id and o.user_id <> caller and o.status = 'active'
          ), '[]'::jsonb)
        ) order by l.created_at desc, l.id)
      from public.members m join public.logs l on l.id = m.log_id
      where m.user_id = caller and m.status = 'active' and l.practice = $1 and l.ended_at is null
    ), '[]'::jsonb),
    -- A used code or an ended log proves it. No list of former members.
    'was_in_log', exists (
      select from public.invites i join public.logs l on l.id = i.log_id
      where i.consumed_by = caller and l.practice = $1
    ) or exists (
      select from public.members m join public.logs l on l.id = m.log_id
      where m.user_id = caller and l.practice = $1 and l.ended_at is not null
    ));
end;
$$;

create function public.return_to_log(log_id uuid, device_nonce uuid, practice boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
  joined uuid;
begin
  if $2 is null then
    raise exception 'No access to this log' using errcode = '22023';
  end if;
  -- Match end_sharing's lock order: log first, then member.
  perform from public.logs l where l.id = $1 and l.practice = $3 and l.ended_at is null for share;
  if found then
    select m.caregiver_id into joined from public.members m
      where m.log_id = $1 and m.user_id = caller and m.status = 'active' for share;
  end if;
  if joined is null then
    raise exception 'No access to this log' using errcode = '22023';
  end if;

  insert into membership_private.device_recovery(log_id, user_id, nonce_hash, practice)
    values ($1, caller, sha256(uuid_send($2)), $3)
    on conflict do nothing;
  if not found and not exists (
    select from membership_private.device_recovery r where r.log_id = $1
      and r.user_id = caller and r.practice = $3 and r.nonce_hash = sha256(uuid_send($2))
  ) then
    raise exception 'No access to this log' using errcode = '22023';
  end if;
  return joined;
end;
$$;

-- Best guess: a push token stays until Apple reports the phone gone.
create function public.members_on_several_devices(log_id uuid, practice boolean) returns setof uuid
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  if not exists (
    select from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = $1 and m.user_id = caller and m.status = 'active'
      and l.practice = $2 and l.ended_at is null
  ) then
    raise exception 'Active caregiver required' using errcode = '42501';
  end if;
  return query
    select d.user_id from public.devices d
    join public.members m on m.log_id = d.log_id and m.user_id = d.user_id
    where d.log_id = $1 and d.apns_token is not null and m.status = 'active'
    group by d.user_id having count(*) > 1;
end;
$$;

revoke all on function public.account_logs(boolean), public.return_to_log(uuid, uuid, boolean),
  public.members_on_several_devices(uuid, boolean) from public, anon, authenticated;
grant execute on function public.account_logs(boolean), public.return_to_log(uuid, uuid, boolean),
  public.members_on_several_devices(uuid, boolean) to authenticated;
