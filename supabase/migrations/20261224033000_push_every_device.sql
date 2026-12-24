-- A change leaves one row in its own transaction and touches no device. The dirty
-- sweep turns rows into device flags and sends. What a push announces is always
-- readable when it arrives, and one batch is one push. Every active device counts,
-- whichever account it uses. The app names its own device in a header; nobody
-- else's can be skipped.
alter table public.devices add column previous_bg_push_at timestamptz;
update public.devices set previous_bg_push_at = last_bg_push_at;

-- Apple: "don't try to send more than two or three" background pushes an hour.
-- Two can go 30 seconds apart, then one per 30 minutes: never four in an hour.
create or replace view push_private.dirty_slots as
  select d.id, d.log_id, d.user_id, d.apns_token, d.widget_token,
    d.bg_dirty and d.apns_token is not null and (d.last_bg_push_at is null
      or d.last_bg_push_at <= now() - interval '30 minutes'
      or (d.last_bg_push_at <= now() - interval '30 seconds'
        and (d.previous_bg_push_at is null or d.previous_bg_push_at <= now() - interval '1 hour'))) as bg_due,
    d.widget_dirty and d.widget_token is not null and (d.last_widget_push_at is null
      or d.last_widget_push_at <= now() - interval '30 seconds') as widget_due
  from public.devices d where exists (select from public.members m
    where (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active');

create table push_private.marks (
  id bigint generated always as identity primary key,
  log_id uuid not null references public.logs on delete cascade,
  bg boolean not null,
  skip_pair bytea,
  taken_by uuid references public.push_jobs on delete cascade
);
alter table push_private.marks enable row level security;
revoke all on push_private.marks from public, anon, authenticated;
create index marks_waiting on push_private.marks(log_id, id) where taken_by is null;
create index marks_parent on push_private.marks(taken_by);
create index marks_log on push_private.marks(log_id);

create function push_private.mark(logs uuid[], bg boolean) returns void
language plpgsql set search_path = '' as $$
declare
  writer text := lower(nullif(current_setting('request.headers', true), '')::jsonb->>'x-device-id');
begin
  insert into push_private.marks(log_id, bg, skip_pair)
    select id, $2, sha256(convert_to(auth.uid()::text || ':' || writer, 'UTF8'))
    from unnest(logs) as l(id);
  perform push_private.wake('{"sweep":"dirty"}');
end;
$$;

create or replace function public.push_dirty() returns setof uuid
language plpgsql security definer set search_path = '' as $$
declare
  lg uuid;
  ids bigint[];
  d push_private.dirty_slots;
  job uuid;
  sent int := 0;
begin
  for lg in
    select log_id from push_private.marks where taken_by is null
    union select log_id from push_private.dirty_slots where bg_due or widget_due
    order by 1
  loop
    begin
      -- Claim exactly the visible rows. A busy device defers this log, never a fraction of it.
      perform from public.logs where id = lg for key share skip locked;
      if not found then continue; end if;
      select array_agg(id) into ids from (
        select id from push_private.marks where log_id = lg and taken_by is null
          order by id for update skip locked
      ) claimed;
      if ids is not null then
        with locked as materialized (
          select dev.id, sha256(convert_to(dev.user_id::text || ':' || dev.id::text, 'UTF8')) as pair
          from public.devices dev join public.members m using (log_id, user_id)
          where dev.log_id = lg and m.status = 'active'
            and (dev.apns_token is not null or dev.widget_token is not null)
          order by dev.id for update of dev nowait
        ), flags as (
          select l.id, bool_or(u.bg) as bg, bool_or(not u.bg) as widget
          from locked l join push_private.marks u on u.skip_pair is distinct from l.pair
          where u.id = any(ids) group by l.id
        )
        update public.devices dev set bg_dirty = dev.bg_dirty or (f.bg and dev.apns_token is not null),
          widget_dirty = dev.widget_dirty or (f.widget and dev.widget_token is not null)
          from flags f where dev.id = f.id;
      end if;
    exception when lock_not_available then
      continue;
    end;
    job := null;
    for d in select * from push_private.dirty_slots where log_id = lg and (bg_due or widget_due)
        order by id limit (100 - sent) for update skip locked loop
      job := gen_random_uuid();
      insert into public.push_jobs(event_id, log_id, planned) values (job, d.log_id, true);
      if d.bg_due then
        update public.devices set previous_bg_push_at = last_bg_push_at, last_bg_push_at = now(), bg_dirty = false
          where id = d.id;
        insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
          values (job, d.id, d.user_id, 'background', sha256(convert_to(d.apns_token, 'UTF8')));
      end if;
      if d.widget_due then
        update public.devices set last_widget_push_at = now(), widget_dirty = false where id = d.id;
        insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
          values (job, d.id, d.user_id, 'widget', sha256(convert_to(d.widget_token, 'UTF8')));
      end if;
      sent := sent + 1;
      return next job;
    end loop;
    if ids is not null then
      -- Inside the gap, or no recipients: no delivery job exists to own the spent marks.
      if job is null then
        job := gen_random_uuid();
        insert into public.push_jobs(event_id, log_id, planned, state) values (job, lg, true, 'done');
      end if;
      update push_private.marks set taken_by = job, skip_pair = null where id = any(ids);
    end if;
    exit when sent = 100;
  end loop;
end;
$$;

create or replace function push_private.sweep() returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform push_private.expire();
  if exists (select from public.push_pending()) or exists (
    select from public.push_jobs where created_at <= now() - interval '1 day'
  ) then perform push_private.wake('{"sweep":"pending"}'); end if;
  if exists (select from push_private.marks where taken_by is null)
      or exists (select from push_private.dirty_slots where bg_due or widget_due)
    then perform push_private.wake('{"sweep":"dirty"}'); end if;
  if exists (select from push_private.retired_channels where channel_deleted_at is null and retry_after<=now()
    and ended_at < now() - interval '12 hours')
    then perform push_private.wake('{"sweep":"channels"}'); end if;
end;
$$;

-- Entries create no jobs. Old entries in a real log are history, not news.
create or replace function push_private.enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform push_private.mark(array_agg(distinct i.log_id), true)
    from inserted i join public.logs l on l.id = i.log_id
    where l.practice or i.at_ms >= floor(extract(epoch from now() - interval '24 hours') * 1000)::bigint
    having count(*) > 0;
  return null;
end;
$$;
create or replace trigger enqueue_push after insert on public.events
  referencing new table as inserted for each statement execute function push_private.enqueue();

-- A widget reads these three times and nothing else.
create function push_private.summary_changed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform push_private.mark(array[new.log_id], false);
  return null;
end;
$$;
create or replace function public.put_summary(log_id uuid, fields jsonb, hlc_w bigint, hlc_c integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
  -- Deleting a log locks it, then its summary. Lock in the same order: the mark needs the log too.
  perform from public.logs l where l.id = $1 for key share;
  if auth.uid() is null or not public.is_member($1) then
    raise exception 'Active member required' using errcode = '42501';
  end if;
  if (jsonb_typeof(fields) = 'object' and $3 >= 0 and $4 >= 0) is not true then
    raise exception 'Invalid summary' using errcode = '22023';
  end if;
  insert into public.summary as s
    (log_id, last_feed_at_ms, last_diaper_at_ms, nursing_since_ms, nursing_by, hlc_w, hlc_c)
    values ($1, (fields->>'last_feed_at_ms')::bigint, (fields->>'last_diaper_at_ms')::bigint,
            (fields->>'nursing_since_ms')::bigint, (fields->>'nursing_by')::uuid, $3, $4)
    on conflict on constraint summary_pkey do update set
      last_feed_at_ms = excluded.last_feed_at_ms, last_diaper_at_ms = excluded.last_diaper_at_ms,
      nursing_since_ms = excluded.nursing_since_ms, nursing_by = excluded.nursing_by,
      hlc_w = excluded.hlc_w, hlc_c = excluded.hlc_c, updated_at = now()
    where (excluded.hlc_w, excluded.hlc_c) > (s.hlc_w, s.hlc_c);
end;
$$;

create trigger mark_widgets_first after insert on public.summary for each row
  when (coalesce(new.last_feed_at_ms, new.last_diaper_at_ms, new.nursing_since_ms) is not null)
  execute function push_private.summary_changed();
create trigger mark_widgets after update on public.summary for each row
  when ((old.last_feed_at_ms, old.last_diaper_at_ms, old.nursing_since_ms)
    is distinct from (new.last_feed_at_ms, new.last_diaper_at_ms, new.nursing_since_ms))
  execute function push_private.summary_changed();

-- Nothing starts on another device any more. Replacing the trigger above holds
-- off new entries, so every job still unplanned here becomes a mark.
update public.devices d set bg_dirty = apns_token is not null, widget_dirty = widget_token is not null
  from public.push_jobs j where j.log_id = d.log_id and j.state = 'pending' and not j.planned;
update public.push_jobs set planned = true where state = 'pending' and not planned;
insert into push_private.retired_channels(generation, log_id, channel_id, ended_at, audience)
  select generation, log_id, channel_id, now(), audience from public.la_sessions
    where state = 'open' and channel_id is not null on conflict do nothing;
update public.la_sessions set state = 'ended', ended_at = now() where state = 'open';

revoke all on function push_private.mark(uuid[], boolean), push_private.summary_changed()
  from public, anon, authenticated;
