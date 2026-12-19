-- register_widget_key already restricts 32-byte digests to the caller's active device.
-- Keep the credential check and the times it authorizes in one database snapshot.
create function public.read_widget_summary(key_hash bytea)
returns table (last_feed_at_ms bigint, last_diaper_at_ms bigint, nursing_since_ms bigint, updated_at_ms bigint)
language sql stable security invoker set search_path = '' as $$
  select s.last_feed_at_ms, s.last_diaper_at_ms, s.nursing_since_ms,
         floor(extract(epoch from coalesce(s.updated_at, l.created_at)) * 1000)::bigint
    from public.devices d
    join public.members m on (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active'
    join public.logs l on l.id = d.log_id and l.practice
    left join public.summary s on s.log_id = d.log_id
    where d.widget_key_hash = $1;
$$;

revoke all on function public.read_widget_summary(bytea) from public, anon, authenticated;
grant execute on function public.read_widget_summary(bytea) to service_role;

-- WidgetKit may enroll before UIApplication receives its background push token.
create or replace function public.register_push_device(p_device uuid, p_log uuid, p_token text, p_caregiver uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is not null and (length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$') then
    raise exception 'Invalid device token' using errcode = '22023';
  end if;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.practice and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active practice membership required' using errcode = '42501';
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
