-- 1. Arrival order is commit order. A phone reads on from the last row it saw, so
--    an upload that commits late must not land behind it.
-- 2. A shared log can start from an earlier one. Its entries keep their author and
--    their exact text, so a real log also takes an author who isn't in it.
create or replace function public.read_event_line() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  payload jsonb;
  practice_log boolean;
  own uuid;
  stored jsonb;
  newest timestamptz;
begin
  if octet_length(new.line) > 4096 or new.line ~ E'[\r\n]' then
    raise exception 'Invalid event line' using errcode = '22023';
  end if;
  payload := new.line::jsonb;
  if (payload->'v' = '2'::jsonb
      and jsonb_typeof(payload->'id') = 'string'
      and jsonb_typeof(payload->'type') = 'string' and length(payload->>'type') > 0
      and jsonb_typeof(payload->'at') = 'number' and payload->>'at' ~ '^-?[0-9]+$'
      and jsonb_typeof(payload->'hlc') = 'array') is not true then
    raise exception 'Invalid event envelope' using errcode = '22023';
  end if;
  if (jsonb_array_length(payload->'hlc') = 2
      and jsonb_typeof(payload->'hlc'->0) = 'number' and payload->'hlc'->>0 ~ '^[0-9]+$'
      and jsonb_typeof(payload->'hlc'->1) = 'number' and payload->'hlc'->>1 ~ '^[0-9]+$') is not true then
    raise exception 'Invalid event clock' using errcode = '22023';
  end if;
  new.id := (payload->>'id')::uuid;
  if new.id::text <> payload->>'id' then
    raise exception 'Invalid event ID' using errcode = '22023';
  end if;
  new.type := payload->>'type';
  new.at_ms := (payload->>'at')::bigint;
  new.by_caregiver := (payload->>'by')::uuid;
  new.hlc_w := (payload->'hlc'->>0)::bigint;
  new.hlc_c := (payload->'hlc'->>1)::integer;
  -- Check first, so an outsider can't hold up a log, and again after waiting.
  for turn in 1..2 loop
    select l.practice, m.caregiver_id into practice_log, own
      from public.members m join public.logs l on l.id = m.log_id
      where m.log_id = new.log_id and m.user_id = auth.uid()
        and m.status = 'active' and l.ended_at is null;
    if not found then
      raise exception 'Active caregiver required' using errcode = '42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('events:' || new.log_id::text, 0));
  end loop;
  -- Both phones may bring the same entry, or one may send it twice. Nothing to add.
  select e.line::jsonb into stored from public.events e
    where e.log_id = new.log_id and e.id = new.id;
  if found then
    if stored = payload then return null; end if;
    raise exception 'Event ID already used' using errcode = '23505';
  end if;
  if (case jsonb_typeof(payload->'by')
        when 'null' then not practice_log
        when 'string' then new.by_caregiver = own or (not practice_log and not exists (
          select from public.members m
            where m.log_id = new.log_id and m.caregiver_id = new.by_caregiver))
      end) is not true then
    -- Another member's entry has its own code: the app keeps that one and sends the rest.
    raise exception 'Not this caregiver''s entry' using errcode =
      case when practice_log or jsonb_typeof(payload->'by') is null then '42501' else '23514' end;
  end if;
  select max(e.created_at) into newest from public.events e where e.log_id = new.log_id;
  new.created_at := greatest(clock_timestamp(), newest + interval '1 microsecond');
  return new;
end;
$$;

-- Each log has its own order. One request can't hold two.
create function push_private.one_log() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select count(distinct i.log_id) from inserted i) > 1 then
    raise exception 'One log per request' using errcode = '22023';
  end if;
  return null;
end;
$$;
revoke all on function push_private.one_log() from public, anon, authenticated;
create trigger one_log after insert on public.events referencing new table as inserted
  for each statement execute function push_private.one_log();

-- Everyone in the log reads these IDs on its entries already. A phone needs them
-- to put a name only on people who are in the log now.
create or replace function public.log_roster(log_id uuid, practice boolean)
returns table(user_id uuid, display_name text, role text, join_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
begin
  if not exists (
    select from public.members m join public.logs l on l.id = m.log_id
      where m.log_id = $1 and m.user_id = caller and m.status = 'active'
        and l.practice = $2 and l.ended_at is null
  ) then
    raise exception 'Active membership required' using errcode = '42501';
  end if;

  return query
    select m.user_id, m.display_name,
           case when m.role = 'owner' then 'owner' else 'partner' end, m.caregiver_id
      from public.members m
      where m.log_id = $1 and m.status = 'active'
      order by (m.role = 'owner') desc, m.display_name, m.user_id;
end;
$$;
