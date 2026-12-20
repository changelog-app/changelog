-- ActivityKit and notification tokens arrive independently. Keep the same device
-- binding whichever arrives first; never move a binding across accounts or logs.
create function public.register_timer_token(
  p_device uuid, p_log uuid, p_caregiver uuid, p_token text, p_session uuid default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
    raise exception 'Invalid timer token' using errcode = '22023';
  end if;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.practice and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active practice membership required' using errcode = '42501';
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
revoke all on function public.register_timer_token(uuid,uuid,uuid,text,uuid) from public, anon, authenticated;
grant execute on function public.register_timer_token(uuid,uuid,uuid,text,uuid) to authenticated;
