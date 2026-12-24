-- Mark devices in the transaction that changes the log, send only from the
-- dirty sweep. What a push announces is always readable when it arrives, and
-- one batch leaves one mark. Every active device counts, whichever account it
-- uses. The app names its own device in a header; nobody else's can be skipped.
alter table public.devices add column previous_bg_push_at timestamptz;
update public.devices set previous_bg_push_at = last_bg_push_at;

create function push_private.mark(logs uuid[], bg boolean) returns void
language plpgsql set search_path = '' as $$
declare
  writer text := lower(nullif(current_setting('request.headers', true), '')::jsonb->>'x-device-id');
begin
  -- Lock in ID order. Set flags that are already set: a sweep may be clearing them.
  perform from public.devices d where d.log_id = any(logs) order by d.id for update;
  update public.devices d set bg_dirty = d.bg_dirty or (bg and d.apns_token is not null),
      widget_dirty = d.widget_dirty or (not bg and d.widget_token is not null)
    from public.members m
    where d.log_id = any(logs) and (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active'
      and (d.id::text = writer and d.user_id = auth.uid()) is not true;
  if exists (select from push_private.dirty_slots s where s.log_id = any(logs) and (s.bg_due or s.widget_due))
    then perform push_private.wake('{"sweep":"dirty"}'); end if;
end;
$$;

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

create or replace function public.push_dirty() returns setof uuid
language plpgsql security definer set search_path = '' as $$
declare
  d push_private.dirty_slots;
  job uuid;
begin
  for d in select * from push_private.dirty_slots where bg_due or widget_due
      order by id limit 100 for update skip locked loop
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
    return next job;
  end loop;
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
