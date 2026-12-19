create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;

create schema push_private;
revoke all on schema push_private from public, anon, authenticated;

-- Events are unique within logs, not across them. event_id is the queue's
-- opaque job ID. A dirty wake has no source event.
alter table public.push_jobs
  add column source_event_id uuid,
  add column planned boolean not null default false,
  add column lease uuid,
  add unique (log_id, source_event_id);
alter table public.push_deliveries
  add column token_hash bytea,
  add column recipient uuid,
  add column claim_lease uuid;
alter table public.devices add column last_widget_push_at timestamptz;
create index push_jobs_pending on public.push_jobs(created_at) where state = 'pending';
create index devices_dirty on public.devices(last_bg_push_at) where bg_dirty and apns_token is not null;
-- A correction can turn a note into a bottle. Later removal must refresh
-- that widget even though neither its original nor its new kind is a feed.
create index events_widget_edits on public.events(log_id, lower(line::jsonb->>'entry'))
  where type = 'correction' and length(line::jsonb->>'entry') = 36
    and line::jsonb #>> '{replacement,kind}' in ('bottle','nursing','diaper');

create function public.push_had_widget_edit(p_log uuid, p_target uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select from public.events where log_id = p_log and type = 'correction'
    and length(line::jsonb->>'entry') = 36 and lower(line::jsonb->>'entry') = p_target::text
    and line::jsonb #>> '{replacement,kind}' in ('bottle','nursing','diaper'));
$$;

create function public.register_push_device(p_device uuid, p_log uuid, p_token text, p_caregiver uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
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
    on conflict (id) do update set apns_token = excluded.apns_token
      where d.user_id = excluded.user_id and d.log_id = excluded.log_id;
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
end;
$$;

-- pg_net's queue is not a secret store. A copied signature can only repeat
-- this idempotent action before expiry, never authorize another request.
create function push_private.signature(secret text, expiry bigint, action text) returns text
language sql immutable strict set search_path = '' as $$
  select encode(extensions.hmac(convert_to('push:v1' || chr(10) || expiry::text || chr(10) || action, 'UTF8'),
    convert_to(secret, 'UTF8'), 'sha256'), 'hex');
$$;

create function push_private.wake(body jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  endpoint text;
  secret text;
  action text;
  expiry bigint := floor(extract(epoch from clock_timestamp()))::bigint + 60;
begin
  select key || ':' || value into strict action from jsonb_each_text(body);
  select decrypted_secret into endpoint from vault.decrypted_secrets where name = 'project_url';
  select decrypted_secret into secret from vault.decrypted_secrets where name = 'push_hook_secret';
  if endpoint is null or endpoint !~ '^https://[a-z0-9]{20}\.supabase\.co/?$'
    or nullif(secret, '') is null then return; end if;
  perform net.http_post(url := rtrim(endpoint, '/') || '/functions/v1/push', body := $1,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-hook-expiry', expiry::text,
      'x-hook-secret', push_private.signature(secret, expiry, action)),
    timeout_milliseconds := 15000);
exception when others then
  -- The durable job must survive a missing secret, extension or network queue.
  return;
end;
$$;

create function push_private.enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  job uuid;
begin
  insert into public.push_jobs(event_id, log_id, source_event_id)
    values (new.id, new.log_id, new.id) on conflict do nothing returning event_id into job;
  if not found then
    insert into public.push_jobs(event_id, log_id, source_event_id)
      values (gen_random_uuid(), new.log_id, new.id) on conflict (log_id, source_event_id) do nothing
      returning event_id into job;
  end if;
  if job is not null then perform push_private.wake(jsonb_build_object('job', job)); end if;
  return new;
end;
$$;
create trigger enqueue_push after insert on public.events for each row execute function push_private.enqueue();

create function public.reserve_bg_slot(device uuid, force boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  update public.devices set last_bg_push_at = now(), bg_dirty = false
    where id = $1 and (force or last_bg_push_at is null or last_bg_push_at <= now() - interval '20 minutes');
  if found then return true; end if;
  update public.devices set bg_dirty = true where id = $1;
  return false;
end;
$$;

create function push_private.expire(p_job uuid default null) returns void
language sql set search_path = '' as $$
  with expired as (
    update public.push_jobs set state = 'dropped', lease = null, lease_until = null
      where state = 'pending' and created_at <= clock_timestamp() - interval '10 minutes'
        and (p_job is null or event_id = p_job) returning event_id
  )
  update public.push_deliveries d set state = case d.state when 'sending' then 'unknown' else 'dropped' end
    from expired where d.event_id = expired.event_id and d.state in ('pending', 'sending');
$$;

create function public.push_pending() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select event_id from public.push_jobs where state = 'pending' and created_at > now() - interval '10 minutes'
    and (lease_until is null or lease_until <= now()) order by created_at, event_id limit 100;
$$;

create function public.push_lease(p_job uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs;
begin
  perform push_private.expire(p_job);
  update public.push_jobs set lease = gen_random_uuid(), lease_until = clock_timestamp() + interval '30 seconds',
    attempts = attempts + 1 where event_id = p_job and state = 'pending'
      and created_at > clock_timestamp() - interval '10 minutes'
      and (lease_until is null or lease_until <= clock_timestamp()) returning * into j;
  if not found then return null; end if;
  -- A previous worker might have reached APNs before losing its lease.
  update public.push_deliveries set state = 'unknown' where event_id = p_job and state = 'sending';
  return jsonb_build_object('lease', j.lease, 'planned', j.planned, 'log_id', j.log_id, 'line',
    (select line from public.events where log_id = j.log_id and id = j.source_event_id));
end;
$$;

-- Lock the parent first in every transition. A stale worker cannot finalize
-- or validate a delivery after another worker has reclaimed the job.
create function push_private.lock_job(p_job uuid, p_lease uuid) returns public.push_jobs
language sql set search_path = '' as $$
  select j.* from public.push_jobs j where event_id = p_job and lease = p_lease and state = 'pending'
    and lease_until > clock_timestamp() and created_at > clock_timestamp() - interval '10 minutes'
    for update;
$$;

create function public.push_plan(p_job uuid, p_lease uuid, p_force boolean, p_widget boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs := push_private.lock_job(p_job, p_lease);
  d public.devices;
begin
  if j.event_id is null or j.planned then return; end if;
  for d in select dev.* from public.events e join public.devices dev on dev.log_id = e.log_id
      join public.members m on (m.log_id, m.user_id) = (dev.log_id, dev.user_id)
      where e.log_id = j.log_id and e.id = j.source_event_id and dev.user_id <> e.created_by
        and m.status = 'active' order by dev.id for update of dev loop
    if d.apns_token is not null and public.reserve_bg_slot(d.id, p_force) then
      insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
        values (p_job, d.id, d.user_id, 'background', sha256(convert_to(d.apns_token, 'UTF8')))
        on conflict (event_id, device_id, kind) do nothing;
    end if;
    if p_widget and d.widget_token is not null and (p_force or d.last_widget_push_at is null
        or d.last_widget_push_at <= now() - interval '20 minutes') then
      update public.devices set last_widget_push_at = now() where id = d.id;
      insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
        values (p_job, d.id, d.user_id, 'widget', sha256(convert_to(d.widget_token, 'UTF8')))
        on conflict (event_id, device_id, kind) do nothing;
    end if;
  end loop;
  update public.push_jobs set planned = true where event_id = p_job;
end;
$$;

create function public.push_dirty() returns setof uuid
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
  job uuid;
begin
  for d in select dev.* from public.devices dev join public.members m
      on (m.log_id, m.user_id) = (dev.log_id, dev.user_id)
      where m.status = 'active' and dev.bg_dirty and dev.apns_token is not null
      and dev.last_bg_push_at <= now() - interval '20 minutes'
      order by dev.id limit 100 for update of dev skip locked loop
    if public.reserve_bg_slot(d.id, false) then
      job := gen_random_uuid();
      insert into public.push_jobs(event_id, log_id, planned) values (job, d.log_id, true);
      insert into public.push_deliveries(event_id, device_id, recipient, kind, token_hash)
        values (job, d.id, d.user_id, 'background', sha256(convert_to(d.apns_token, 'UTF8')));
      return next job;
    end if;
  end loop;
end;
$$;

create function public.push_claim(p_job uuid, p_lease uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs := push_private.lock_job(p_job, p_lease);
  d public.push_deliveries;
begin
  if j.event_id is null or not j.planned then return null; end if;
  update public.push_deliveries set state = 'sending', attempts = attempts + 1, claim_lease = p_lease
    where id = (select id from public.push_deliveries where event_id = p_job and state = 'pending'
      and claim_lease is distinct from p_lease order by id limit 1) returning * into d;
  if found then return jsonb_build_object('id', d.id, 'kind', d.kind); end if;
  -- Leave explicitly retryable work on its 30-second lease; never spin on a 429.
  update public.push_jobs set state = 'done', lease_until = null, lease = null where event_id = p_job
    and not exists (select from public.push_deliveries where event_id = p_job and state in ('pending', 'sending'));
  return null;
end;
$$;

create function public.push_validate(p_id bigint, p_lease uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  d public.push_deliveries;
  j public.push_jobs;
  token text;
begin
  select * into d from public.push_deliveries where id = p_id;
  j := push_private.lock_job(d.event_id, p_lease);
  select * into d from public.push_deliveries where id = p_id and claim_lease = p_lease and state = 'sending';
  if j.event_id is null or not found then return null; end if;
  select case d.kind when 'background' then dev.apns_token when 'widget' then dev.widget_token end
    into token from public.devices dev join public.members m on (m.log_id, m.user_id) = (dev.log_id, dev.user_id)
    where dev.id = d.device_id and dev.log_id = j.log_id and dev.user_id = d.recipient and m.status = 'active';
  if token is not null and sha256(convert_to(token, 'UTF8')) = d.token_hash then return token; end if;
  update public.push_deliveries set state = 'dropped', last_reason = 'DestinationChanged' where id = p_id;
  return null;
end;
$$;

create function public.push_finish(p_id bigint, p_lease uuid, p_status integer, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  d public.push_deliveries;
  j public.push_jobs;
begin
  select * into d from public.push_deliveries where id = p_id;
  j := push_private.lock_job(d.event_id, p_lease);
  if j.event_id is null then return; end if;
  update public.push_deliveries set
    state = case when p_status is null then 'unknown' when p_status = 200 then 'sent'
      when p_status in (429, 500, 503) then 'pending' else 'dropped' end,
    sent_at = case when p_status = 200 then clock_timestamp() end, last_status = p_status, last_reason = p_reason
    where id = p_id and claim_lease = p_lease and state = 'sending' returning * into d;
  if found and ((p_status = 400 and p_reason = 'BadDeviceToken') or (p_status = 410 and p_reason = 'Unregistered')) then
    if d.kind = 'background' then
      update public.devices set apns_token = null, bg_dirty = false where id = d.device_id and log_id = j.log_id
        and user_id = d.recipient and sha256(convert_to(apns_token, 'UTF8')) = d.token_hash;
    elsif d.kind = 'widget' then
      update public.devices set widget_token = null where id = d.device_id and log_id = j.log_id
        and user_id = d.recipient and sha256(convert_to(widget_token, 'UTF8')) = d.token_hash;
    end if;
  end if;
end;
$$;

create function push_private.sweep() returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform push_private.expire();
  -- Pending sweep also prunes day-old jobs and their cascading deliveries.
  if exists (select from public.push_pending()) or exists (
    select from public.push_jobs where created_at <= now() - interval '1 day'
  ) then perform push_private.wake('{"sweep":"pending"}'); end if;
  if exists (select from public.devices d join public.members m on (m.log_id, m.user_id) = (d.log_id, d.user_id)
    where m.status = 'active' and d.bg_dirty and d.apns_token is not null and d.last_bg_push_at <= now() - interval '20 minutes')
    then perform push_private.wake('{"sweep":"dirty"}'); end if;
  if exists (select from public.la_sessions where state = 'ended' and ended_at < now() - interval '12 hours'
    and channel_id is not null and channel_deleted_at is null)
    then perform push_private.wake('{"sweep":"channels"}'); end if;
end;
$$;
select cron.schedule('push-sweep', '* * * * *', 'select push_private.sweep()');

revoke all on all functions in schema push_private from public, anon, authenticated;
revoke all on function public.register_push_device(uuid,uuid,text,uuid), public.push_had_widget_edit(uuid,uuid), public.reserve_bg_slot(uuid,boolean),
  public.push_pending(), public.push_dirty(), public.push_lease(uuid), public.push_plan(uuid,uuid,boolean,boolean),
  public.push_claim(uuid,uuid), public.push_validate(bigint,uuid), public.push_finish(bigint,uuid,integer,text)
  from public, anon, authenticated;
grant execute on function public.register_push_device(uuid,uuid,text,uuid) to authenticated;
grant execute on function public.push_had_widget_edit(uuid,uuid), public.reserve_bg_slot(uuid,boolean), public.push_pending(), public.push_dirty(),
  public.push_lease(uuid), public.push_plan(uuid,uuid,boolean,boolean), public.push_claim(uuid,uuid),
  public.push_validate(bigint,uuid), public.push_finish(bigint,uuid,integer,text) to service_role;
