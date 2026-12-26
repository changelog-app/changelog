-- A total is right or hidden (#743). `complete` says that `marks` has every feed and diaper
-- of its 12 hours, each with its details. Builds through 2836 don't say it, and neither does
-- a phone that had to leave something out. Anything but `true` counts as not said.
create or replace function push_private.widget_content(raw jsonb) returns jsonb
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
        or (m->>'side' in ('left', 'right', 'both')) is false
        or (jsonb_typeof(nullif(m->'ml', 'null')) = 'number' and (m->>'ml')::double precision >= 0) is false
        or (m->>'diaper' in ('wet', 'dirty', 'mixed')) is false)
    or (feed is not null and (feed->>'kind' in ('nursing', 'bottle')) is not true)
    or (feed->>'side' in ('left', 'right', 'both')) is false
    or (diaper is not null and (diaper->>'kind' in ('wet', 'dirty', 'mixed')) is not true) then
    return null;
  end if;
  -- A detail is there or it isn't: a widget must tell "unknown" from zero.
  select coalesce(jsonb_agg(jsonb_build_object('at_ms', (m->>'at_ms')::bigint, 'kind', m->>'kind', 'side', m->>'side')
      || jsonb_strip_nulls(jsonb_build_object(
        'ml', case m->>'kind' when 'bottle' then (m->>'ml')::double precision end,
        'diaper', case m->>'kind' when 'diaper' then m->>'diaper' end)) order by n), '[]') into marks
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
      'from_min', (estimate->>'from_min')::integer) end)
    || case when raw->'complete' = 'true' then '{"complete":true}' else '{}'::jsonb end;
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
-- another day: a note must not wake anyone. Totals show only from complete content.
create or replace function push_private.widget_changed(old_content jsonb, new_content jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select new_content is not null and (
    (old_content->'feed', old_content->'diaper', old_content->'complete')
      is distinct from (new_content->'feed', new_content->'diaper', new_content->'complete')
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

-- Content that isn't complete can look the same although a total changed: builds through 2836
-- send no amount for an entry from before midnight. Go by what arrived instead.
create function push_private.entries_arrived(log uuid, since timestamptz) returns boolean
language sql stable set search_path = '' as $$
  select exists (select from public.events e where e.log_id = log and e.created_at > since
    and e.type in ('bottle', 'diaper', 'nursingStart', 'nursingStop', 'stopUndone', 'correction'));
$$;
revoke all on function push_private.entries_arrived(uuid, timestamptz) from public, anon, authenticated;

create or replace trigger mark_widgets after update on public.summary for each row
  when ((old.last_feed_at_ms, old.last_diaper_at_ms, old.nursing_since_ms)
    is distinct from (new.last_feed_at_ms, new.last_diaper_at_ms, new.nursing_since_ms)
    or push_private.widget_changed(old.content, new.content)
    or (new.content->'complete' is distinct from 'true'
      and push_private.entries_arrived(new.log_id, old.content_through)))
  execute function push_private.summary_changed();
