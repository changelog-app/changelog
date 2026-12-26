-- A widget counts the same 12 hours its timeline draws (#743), so each mark says what it
-- adds: `ml` for a bottle, `diaper` for a diaper. Everything else is as in #731: only
-- these fields, only these values. Builds through 2836 send neither and ignore both.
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
