-- A widget first asks whether the log changed since this phone caught up. The
-- summary's write time can't answer: every phone republishes the same times.
create or replace function public.read_widget_summary(key_hash bytea)
returns table (last_feed_at_ms bigint, last_diaper_at_ms bigint, nursing_since_ms bigint, updated_at_ms bigint)
language sql stable security invoker set search_path = '' as $$
  select s.last_feed_at_ms, s.last_diaper_at_ms, s.nursing_since_ms,
         floor(extract(epoch from coalesce((select max(e.created_at) from public.events e where e.log_id = d.log_id),
           l.created_at)) * 1000)::bigint
    from public.devices d
    join public.members m on (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active'
    join public.logs l on l.id = d.log_id and l.ended_at is null
    left join public.summary s on s.log_id = d.log_id
    where d.widget_key_hash = $1;
$$;
