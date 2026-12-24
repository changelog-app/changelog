-- Deleting a log, erasing an account and ending sharing lock the log, then its
-- members. Registration locked them the other way round, so either could fail
-- with a deadlock. Lock the log first here too; every check stays.
create or replace function public.register_push_device(p_device uuid, p_log uuid, p_token text, p_caregiver uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is not null and (length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$') then
    raise exception 'Invalid device token' using errcode = '22023';
  end if;
  perform from public.logs l where l.id = p_log for share;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.ended_at is null and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
  insert into public.devices as d (id, log_id, user_id, apns_token)
    values (p_device, p_log, auth.uid(), p_token)
    on conflict (id) do update set apns_token = coalesce(excluded.apns_token, d.apns_token)
      where d.user_id = excluded.user_id and d.log_id = excluded.log_id;
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
end;
$$;

create or replace function public.register_timer_token(
  p_device uuid, p_log uuid, p_caregiver uuid, p_token text, p_session uuid default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
    raise exception 'Invalid timer token' using errcode = '22023';
  end if;
  perform from public.logs l where l.id = p_log for share;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.ended_at is null and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
  insert into public.devices as d (id, log_id, user_id, pts_token)
    values (p_device, p_log, auth.uid(), case when p_session is null then p_token end)
    on conflict (id) do update set pts_token = coalesce(excluded.pts_token, d.pts_token)
      where d.user_id = excluded.user_id and d.log_id = excluded.log_id;
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
  if p_session is not null then
    insert into public.activity_tokens(device_id, session_id, token)
      values (p_device, p_session, p_token)
      on conflict (device_id, session_id) do update set token = excluded.token;
  end if;
end;
$$;

create or replace function public.update_timer_token(
  p_device uuid, p_log uuid, p_caregiver uuid, p_token text, p_session uuid default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
    raise exception 'Invalid timer token' using errcode = '22023';
  end if;
  perform from public.logs l where l.id = p_log for share;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.ended_at is null and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
  -- Hold the device row through the session-token write so deletion serializes with both forms.
  update public.devices d set pts_token = case when p_session is null then p_token else d.pts_token end
    where d.id = p_device and d.log_id = p_log and d.user_id = auth.uid();
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
  if p_session is not null then
    insert into public.activity_tokens(device_id, session_id, token)
      values (p_device, p_session, p_token)
      on conflict (device_id, session_id) do update set token = excluded.token;
  end if;
end;
$$;
