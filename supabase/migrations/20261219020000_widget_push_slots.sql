alter table public.devices
  add column widget_dirty boolean not null default false,
  add column widget_source_at timestamptz;
create index devices_widget_dirty on public.devices(last_widget_push_at)
  where widget_dirty and widget_token is not null;

-- A revoked token must not leave an old wake queued for later registration.
create function push_private.clear_widget_dirty() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.widget_dirty := false;
  new.widget_source_at := null;
  return new;
end;
$$;
revoke all on function push_private.clear_widget_dirty() from public, anon, authenticated;
create trigger clear_widget_dirty before update of widget_token on public.devices
  for each row when (new.widget_token is null) execute function push_private.clear_widget_dirty();

create or replace function public.push_plan(p_job uuid, p_lease uuid, p_force boolean, p_widget boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs := push_private.lock_job(p_job, p_lease);
  d public.devices;
  source_at timestamptz;
  projected_at timestamptz;
begin
  if j.event_id is null or j.planned then return; end if;
  if p_widget then
    select e.created_at, s.updated_at into source_at, projected_at from public.events e
      left join public.summary s on s.log_id = e.log_id
      where e.log_id = j.log_id and e.id = j.source_event_id;
  end if;
  for d in select dev.* from public.events e join public.devices dev on dev.log_id = e.log_id
      join public.members m on (m.log_id, m.user_id) = (dev.log_id, dev.user_id)
      where e.log_id = j.log_id and e.id = j.source_event_id and dev.user_id <> e.created_by
        and m.status = 'active' order by dev.id for update of dev loop
    if d.apns_token is not null and public.reserve_bg_slot(d.id, p_force) then
      insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
        values (p_job, d.id, d.user_id, 'background', sha256(convert_to(d.apns_token, 'UTF8')));
    end if;
    if p_widget and d.widget_token is not null then
      if p_force or d.last_widget_push_at is null or d.last_widget_push_at <= now() - interval '20 minutes' then
        -- Events arrive before put_summary. If the projection lags this send,
        -- keep one catch-up due after publication, not one hook per idle minute.
        update public.devices set last_widget_push_at = now(),
          widget_source_at = greatest(d.widget_source_at, source_at),
          widget_dirty = projected_at is null or projected_at < greatest(d.widget_source_at, source_at)
          where id = d.id;
        insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
          values (p_job, d.id, d.user_id, 'widget', sha256(convert_to(d.widget_token, 'UTF8')));
      else
        update public.devices set widget_dirty = true, widget_source_at = greatest(d.widget_source_at, source_at)
          where id = d.id;
      end if;
    end if;
  end loop;
  update public.push_jobs set planned = true where event_id = p_job;
end;
$$;

-- Both the signed cron wake and its worker check the same per-token budgets.
create view push_private.dirty_slots as
  select d.id, d.log_id, d.user_id, d.apns_token, d.widget_token,
    d.bg_dirty and d.apns_token is not null and d.last_bg_push_at <= now() - interval '20 minutes' as bg_due,
    d.widget_dirty and d.widget_token is not null and d.last_widget_push_at <= now() - interval '20 minutes'
      and exists (select from public.summary s where s.log_id = d.log_id and s.updated_at >= d.widget_source_at) as widget_due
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
      update public.devices set last_bg_push_at = now(), bg_dirty = false where id = d.id;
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

create or replace function push_private.sweep() returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform push_private.expire();
  if exists (select from public.push_pending()) or exists (
    select from public.push_jobs where created_at <= now() - interval '1 day'
  ) then perform push_private.wake('{"sweep":"pending"}'); end if;
  if exists (select from push_private.dirty_slots where bg_due or widget_due)
    then perform push_private.wake('{"sweep":"dirty"}'); end if;
  if exists (select from public.la_sessions where state = 'ended' and ended_at < now() - interval '12 hours'
    and channel_id is not null and channel_deleted_at is null)
    then perform push_private.wake('{"sweep":"channels"}'); end if;
end;
$$;
