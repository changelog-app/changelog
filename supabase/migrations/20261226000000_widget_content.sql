-- A widget shows more than times (#731). The phone that writes the summary also sends
-- what a widget shows, built by the app from the entries the server has. The server
-- never folds entries itself. It stores the content with the newest entry it covers
-- and gives it out only while the log has nothing newer.
alter table public.summary add column content jsonb, add column content_through timestamptz;

-- Only these fields, only these values. Anything else is left out, never stored: no
-- note, name, milk type, growth or pump can get through. Unusable content is null.
create function push_private.widget_content(raw jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  marks jsonb;
  feed jsonb := nullif(raw->'feed', 'null'::jsonb);
  diaper jsonb := nullif(raw->'diaper', 'null'::jsonb);
  estimate jsonb := nullif(raw->'estimate', 'null'::jsonb);
begin
  if jsonb_typeof(raw) is distinct from 'object' or jsonb_typeof(raw->'marks') is distinct from 'array'
    or jsonb_array_length(raw->'marks') > 48 then
    return null;
  end if;
  if exists (select from jsonb_array_elements(raw->'marks') m
      where (m->>'kind' in ('nursing', 'bottle', 'diaper')) is not true
        or (m->>'side' in ('left', 'right', 'both')) is false)
    or (feed is not null and (feed->>'kind' in ('nursing', 'bottle')) is not true)
    or (feed->>'side' in ('left', 'right', 'both')) is false
    or (diaper is not null and (diaper->>'kind' in ('wet', 'dirty', 'mixed')) is not true) then
    return null;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('at_ms', (m->>'at_ms')::bigint, 'kind', m->>'kind', 'side', m->>'side')
      order by n), '[]') into marks
    from jsonb_array_elements(raw->'marks') with ordinality t(m, n);
  raw := jsonb_build_object(
    'since_ms', (raw->>'since_ms')::bigint, 'day_ms', (raw->>'day_ms')::bigint,
    'feeds', (raw->>'feeds')::integer, 'bottle_ml', (raw->>'bottle_ml')::double precision,
    'wet', (raw->>'wet')::integer, 'dirty', (raw->>'dirty')::integer, 'marks', marks,
    'feed', case when feed is not null then jsonb_build_object('at_ms', (feed->>'at_ms')::bigint,
      'kind', feed->>'kind', 'side', feed->>'side', 'ml', (feed->>'ml')::double precision) end,
    'diaper', case when diaper is not null then jsonb_build_object('at_ms', (diaper->>'at_ms')::bigint,
      'kind', diaper->>'kind') end,
    'estimate', case when estimate is not null then jsonb_build_object('at_ms', (estimate->>'at_ms')::bigint,
      'from_min', (estimate->>'from_min')::integer) end);
  -- A number is missing.
  if exists (select from (values (raw->'since_ms'), (raw->'day_ms'), (raw->'feeds'), (raw->'bottle_ml'), (raw->'wet'),
        (raw->'dirty'), (raw#>'{feed,at_ms}'), (raw#>'{diaper,at_ms}'), (raw#>'{estimate,at_ms}'),
        (raw#>'{estimate,from_min}')) v(number) where number = 'null')
    or exists (select from jsonb_array_elements(marks) m where m->'at_ms' = 'null') then
    return null;
  end if;
  return raw;
exception when data_exception then
  return null;
end;
$$;

-- Would a widget look different? Not because time passed or another phone counts
-- another day: a note must not wake anyone.
create function push_private.widget_changed(old_content jsonb, new_content jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select new_content is not null and (
    (old_content->'feed', old_content->'diaper') is distinct from (new_content->'feed', new_content->'diaper')
    or (old_content->'day_ms' = new_content->'day_ms' and
      (old_content->'feeds', old_content->'bottle_ml', old_content->'wet', old_content->'dirty', old_content->'estimate')
      is distinct from
      (new_content->'feeds', new_content->'bottle_ml', new_content->'wet', new_content->'dirty', new_content->'estimate'))
    or exists (
      select from (
        select o.m, 1 as n from jsonb_array_elements(old_content->'marks') o(m)
        union all select w.m, -1 from jsonb_array_elements(new_content->'marks') w(m)
      ) t
      where (m->>'at_ms')::bigint
        >= greatest((old_content->>'since_ms')::bigint, (new_content->>'since_ms')::bigint)
      group by m having sum(n) <> 0));
$$;

-- `fields` may carry `content` and `through`, the newest entry the content covers.
-- Builds up to 2782 send neither.
create or replace function public.put_summary(log_id uuid, fields jsonb, hlc_w bigint, hlc_c integer) returns void
language plpgsql security definer set search_path = '' as $$
declare
  shown jsonb := push_private.widget_content(fields->'content');
  newest timestamptz;
begin
  if auth.uid() is null or not public.is_member($1) then
    raise exception 'Active member required' using errcode = '42501';
  end if;
  -- Wait for a save in flight. Otherwise this call can miss its entry and still replace its row.
  perform pg_advisory_xact_lock(hashtextextended('events:' || $1::text, 0));
  -- Deleting a log locks it, then its summary. Lock in the same order: the mark needs the log too.
  perform from public.logs l where l.id = $1 for key share;
  if auth.uid() is null or not public.is_member($1) then
    raise exception 'Active member required' using errcode = '42501';
  end if;
  if (jsonb_typeof(fields) = 'object' and $3 >= 0 and $4 >= 0) is not true then
    raise exception 'Invalid summary' using errcode = '22023';
  end if;
  select max(e.created_at) into newest from public.events e where e.log_id = $1;
  -- Only a phone that has the whole log can say what a widget shows. One that is behind
  -- says so itself: its times are old too. It publishes again once it caught up.
  if shown is not null and not exists (select from public.events e
      where e.log_id = $1 and e.id::text = lower(fields->>'through') and e.created_at = newest) then
    return;
  end if;
  -- One source for both, so the times always match the content.
  if shown is not null then
    fields := fields || jsonb_build_object('last_feed_at_ms', shown#>'{feed,at_ms}',
      'last_diaper_at_ms', shown#>'{diaper,at_ms}');
  end if;
  insert into public.summary as s
    (log_id, last_feed_at_ms, last_diaper_at_ms, nursing_since_ms, nursing_by, hlc_w, hlc_c, content, content_through)
    values ($1, (fields->>'last_feed_at_ms')::bigint, (fields->>'last_diaper_at_ms')::bigint,
            (fields->>'nursing_since_ms')::bigint, (fields->>'nursing_by')::uuid, $3, $4,
            shown, case when shown is not null then newest end)
    on conflict on constraint summary_pkey do update set
      last_feed_at_ms = excluded.last_feed_at_ms, last_diaper_at_ms = excluded.last_diaper_at_ms,
      nursing_since_ms = excluded.nursing_since_ms, nursing_by = excluded.nursing_by,
      hlc_w = case when (excluded.hlc_w, excluded.hlc_c) > (s.hlc_w, s.hlc_c) then excluded.hlc_w else s.hlc_w end,
      hlc_c = case when (excluded.hlc_w, excluded.hlc_c) > (s.hlc_w, s.hlc_c) then excluded.hlc_c else s.hlc_c end,
      -- Times alone, from an older build, clear what no longer fits.
      content = excluded.content, content_through = excluded.content_through, updated_at = now()
    -- Stored content that covers the log stays with its times.
    where (s.content_through is null or s.content_through < newest)
      -- A phone with the whole log is right, whatever its clock says.
      and ((excluded.hlc_w, excluded.hlc_c) > (s.hlc_w, s.hlc_c) or excluded.content is not null);
end;
$$;

-- Entries and what a widget shows after them, in one transaction. An app that iOS ends
-- in between can't leave one without the other. `seen` is the newest entry the phone
-- had. If someone else logged since, only the entries are stored.
create function public.add_events(log_id uuid, lines text[], seen uuid, fields jsonb, hlc_w bigint, hlc_c integer)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare
  ids uuid[];
  known timestamptz;
  newest uuid;
begin
  -- Check first, so an outsider can't hold up a log. The insert checks again after waiting.
  if not public.is_member($1) then
    raise exception 'Active member required' using errcode = '42501';
  end if;
  if cardinality(lines) between 1 and 1000 is not true then
    raise exception 'Invalid entries' using errcode = '22023';
  end if;
  -- The insert takes the same lock. Nobody else can add an entry until this commits.
  perform pg_advisory_xact_lock(hashtextextended('events:' || $1::text, 0));
  insert into public.events(log_id, line) select $1, l.line from unnest(lines) with ordinality l(line, n) order by l.n
    on conflict on constraint events_pkey do nothing;
  select array_agg((l.line::jsonb->>'id')::uuid) into ids from unnest(lines) l(line);
  select e.created_at into known from public.events e where e.log_id = $1 and e.id = seen;
  -- An unknown `seen` covers nothing: every other entry counts as missed.
  if exists (select from public.events e where e.log_id = $1 and e.id <> all(ids)
      and (known is null or e.created_at > known)) then
    return false;
  end if;
  select e.id into newest from public.events e where e.log_id = $1 order by e.created_at desc limit 1;
  begin
    perform public.put_summary($1, fields || jsonb_build_object('through', newest), $5, $6);
  exception when data_exception then
    -- An unusable summary never costs the entries.
    return false;
  end;
  return true;
end;
$$;

-- What read_widget_summary gives the same devices, plus the content while it covers the
-- whole log. The older function stays for a function deployed before this migration.
create function public.read_widget(key_hash bytea)
returns table (last_feed_at_ms bigint, last_diaper_at_ms bigint, nursing_since_ms bigint, updated_at_ms bigint,
  content jsonb)
language sql stable security invoker set search_path = '' as $$
  select s.last_feed_at_ms, s.last_diaper_at_ms, s.nursing_since_ms,
         floor(extract(epoch from coalesce(e.newest, l.created_at)) * 1000)::bigint,
         case when s.content_through = e.newest then s.content end
    from public.devices d
    join public.members m on (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active'
    join public.logs l on l.id = d.log_id and l.ended_at is null
    left join public.summary s on s.log_id = d.log_id
    cross join lateral (select max(created_at) as newest from public.events where log_id = d.log_id) e
    where d.widget_key_hash = $1;
$$;

create or replace trigger mark_widgets after update on public.summary for each row
  when ((old.last_feed_at_ms, old.last_diaper_at_ms, old.nursing_since_ms)
    is distinct from (new.last_feed_at_ms, new.last_diaper_at_ms, new.nursing_since_ms)
    or push_private.widget_changed(old.content, new.content))
  execute function push_private.summary_changed();

revoke all on function push_private.widget_content(jsonb), push_private.widget_changed(jsonb, jsonb),
  public.add_events(uuid, text[], uuid, jsonb, bigint, integer), public.read_widget(bytea)
  from public, anon, authenticated;
grant execute on function public.add_events(uuid, text[], uuid, jsonb, bigint, integer) to authenticated;
grant execute on function public.read_widget(bytea) to service_role;
