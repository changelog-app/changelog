create function public.revoke_widget_device(device_id uuid, key_hash bytea)
returns boolean language plpgsql security invoker set search_path = '' as $$
begin
  merge into public.devices d
    using (values ($1, $2)) as credential(id, digest)
    on d.id = credential.id
    when matched and d.widget_key_hash = credential.digest then delete;
  return found;
end;
$$;

revoke all on function public.revoke_widget_device(uuid,bytea) from public, anon, authenticated;
grant execute on function public.revoke_widget_device(uuid,bytea) to service_role;

create function public.register_push_device_with_widget_key(
  p_device uuid, p_log uuid, p_token text, p_caregiver uuid, p_key_hash bytea
) returns void language plpgsql security invoker set search_path = '' as $$
begin
  perform public.register_push_device(p_device, p_log, p_token, p_caregiver);
  perform public.register_widget_key(p_device, p_key_hash);
end;
$$;

revoke all on function public.register_push_device_with_widget_key(uuid,uuid,text,uuid,bytea)
  from public, anon, authenticated, service_role;
grant execute on function public.register_push_device_with_widget_key(uuid,uuid,text,uuid,bytea)
  to authenticated;

create function public.update_timer_token(
  p_device uuid, p_log uuid, p_caregiver uuid, p_token text, p_session uuid default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
    raise exception 'Invalid timer token' using errcode = '22023';
  end if;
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

revoke all on function public.update_timer_token(uuid,uuid,uuid,text,uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.update_timer_token(uuid,uuid,uuid,text,uuid) to authenticated;
