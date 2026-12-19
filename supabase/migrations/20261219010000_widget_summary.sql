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
