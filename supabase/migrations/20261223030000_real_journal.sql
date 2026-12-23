-- Keep the existing RPC grants and trigger bindings. Only real logs accept
-- explicit JSON null for history written before caregiver attribution.
create or replace function public.read_event_line() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  payload jsonb;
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
  if not exists (
    select 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = new.log_id and m.user_id = auth.uid()
      and m.status = 'active' and l.ended_at is null
      and ((jsonb_typeof(payload->'by') = 'string' and m.caregiver_id = new.by_caregiver)
           or (not l.practice and payload->'by' = 'null'::jsonb))
  ) then
    raise exception 'Active caregiver required' using errcode = '42501';
  end if;
  return new;
end;
$$;

create or replace function push_private.enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  job uuid;
begin
  if new.at_ms < floor(extract(epoch from now() - interval '24 hours') * 1000)::bigint
      and exists (select from public.logs where id = new.log_id and not practice) then
    return new;
  end if;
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

create or replace function public.read_widget_summary(key_hash bytea)
returns table (last_feed_at_ms bigint, last_diaper_at_ms bigint, nursing_since_ms bigint, updated_at_ms bigint)
language sql stable security invoker set search_path = '' as $$
  select s.last_feed_at_ms, s.last_diaper_at_ms, s.nursing_since_ms,
         floor(extract(epoch from coalesce(s.updated_at, l.created_at)) * 1000)::bigint
    from public.devices d
    join public.members m on (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active'
    join public.logs l on l.id = d.log_id and l.ended_at is null
    left join public.summary s on s.log_id = d.log_id
    where d.widget_key_hash = $1;
$$;

create or replace function public.register_push_device(p_device uuid, p_log uuid, p_token text, p_caregiver uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is not null and (length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$') then
    raise exception 'Invalid device token' using errcode = '22023';
  end if;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.ended_at is null and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
  insert into public.devices as d (id, log_id, user_id, apns_token)
    values (p_device, p_log, auth.uid(), p_token)
    on conflict (id) do update set apns_token = coalesce(excluded.apns_token, d.apns_token)
      where d.user_id = excluded.user_id and d.log_id = excluded.log_id;
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
end;
$$;

create or replace function public.register_timer_token(
  p_device uuid, p_log uuid, p_caregiver uuid, p_token text, p_session uuid default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or length(p_token) not between 2 and 512
      or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
    raise exception 'Invalid timer token' using errcode = '22023';
  end if;
  perform 1 from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = p_log and l.ended_at is null and m.user_id = auth.uid()
      and m.caregiver_id = p_caregiver and m.status = 'active' for share of m, l;
  if not found then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
  insert into public.devices as d (id, log_id, user_id, pts_token)
    values (p_device, p_log, auth.uid(), case when p_session is null then p_token end)
    on conflict (id) do update set pts_token = coalesce(excluded.pts_token, d.pts_token)
      where d.user_id = excluded.user_id and d.log_id = excluded.log_id;
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
  if p_session is not null then
    insert into public.activity_tokens(device_id, session_id, token)
      values (p_device, p_session, p_token)
      on conflict (device_id, session_id) do update set token = excluded.token;
  end if;
end;
$$;

create or replace function public.push_activity_plan(p_job uuid,p_lease uuid,p_force boolean,p_widget boolean,
  p_root uuid,p_count integer,p_start bigint,p_end bigint,p_reopen uuid,p_previous_end bigint) returns void
language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs := push_private.lock_job(p_job,p_lease);
  s public.la_sessions;
  root public.events;
  owner_user uuid;
  next_generation uuid;
  kind text;
  start_new boolean;
  rotate boolean;
  start_ms bigint;
  end_ms bigint;
  deleted boolean;
begin
  if j.event_id is null or j.planned then return; end if;
  -- Serialize generations, including the first plan before a session row exists.
  perform pg_advisory_xact_lock(hashtextextended(j.log_id::text || p_root::text,0));
  if jsonb_array_length(public.push_activity_history(j.log_id,p_root)) <> p_count then
    raise exception 'Session history changed' using errcode='40001';
  end if;
  select * into root from public.events where log_id=j.log_id and id=p_root
    and exists (select from public.logs where id=j.log_id and ended_at is null);
  select * into s from public.la_sessions where log_id=j.log_id and start_id=p_root for update;
  rotate := p_reopen is not null and s.reopen_event is distinct from p_reopen
    and s.state is not distinct from 'open' and p_start is not null and p_end is null;
  start_new := p_start is not null and p_end is null and (s.state is distinct from 'open' or rotate);
  select created_by into owner_user from public.events where log_id=j.log_id and id=coalesce(p_reopen,p_root);
  -- A correction can end or reopen the timer without a stop/start wire type.
  perform public.push_plan(p_job,p_lease,p_force or (root.id is not null and
    ((s.state is not distinct from 'open' and (p_end is not null or p_start is null)) or start_new)),p_widget);
  if root.id is null or not (select planned from public.push_jobs where event_id=p_job) then return; end if;
  start_ms := case when rotate then s.started_at_ms else coalesce(p_start,s.started_at_ms) end;
  end_ms := coalesce(case when rotate then p_previous_end else p_end end,(extract(epoch from now())*1000)::bigint);
  deleted := p_start is null or (rotate and p_previous_end is null);
  if s.state='open' and (p_end is not null or p_start is null or rotate) then
    kind := 'la_end';
    update public.la_sessions set state='ended',ended_at=now(),
      started_at_ms=coalesce(p_start,s.started_at_ms) where log_id=j.log_id and start_id=p_root;
    if s.channel_id is not null then
      insert into push_private.retired_channels(generation,log_id,channel_id,ended_at,audience)
        values (s.generation,j.log_id,s.channel_id,now(),s.audience);
    end if;
  elsif s.state='open' and p_start <> s.started_at_ms then
    kind := 'la_update';
    update public.la_sessions set started_at_ms=p_start where log_id=j.log_id and start_id=p_root;
  end if;
  if kind is not null and s.channel_id is not null then
    insert into public.push_deliveries(event_id,kind,la_root,la_generation,la_start_ms,la_end_ms,la_deleted)
      values (p_job,kind,p_root,s.generation,start_ms,end_ms,deleted);
  end if;
  insert into public.push_deliveries(event_id,kind,la_root,la_generation,la_start_ms,la_end_ms,la_deleted,
      device_id,recipient,token_hash)
    select p_job,kind,p_root,s.generation,start_ms,end_ms,deleted,
      d.id,d.user_id,sha256(convert_to(t.token,'UTF8'))
    from public.activity_tokens t join public.devices d on d.id=t.device_id
    join public.members m on (m.log_id,m.user_id)=(d.log_id,d.user_id)
    where kind is not null and t.session_id=p_root and d.log_id=j.log_id and d.user_id=s.starter_user and m.status='active'
      -- Undo may have already registered a new local token under the same session ID.
      and not (rotate and s.starter_user=owner_user);
  if start_new then
    next_generation := gen_random_uuid();
    -- ActivityKit needs a string byID. A session ID marks a private timer,
    -- so use an opaque marker for unattributed starts. Never expose the account ID.
    insert into public.la_sessions(log_id,start_id,generation,reopen_event,state,started_at_ms,started_by,starter_user)
      values (j.log_id,p_root,next_generation,p_reopen,'open',p_start,coalesce(root.by_caregiver,gen_random_uuid()),owner_user)
      on conflict (log_id,start_id) do update set generation=next_generation, reopen_event=p_reopen,
        state='open', started_at_ms=p_start, starter_user=owner_user, channel_id=null, channel_deleted_at=null,
        ended_at=null, audience='[]';
    insert into public.push_deliveries(event_id,kind,la_root,la_generation)
      values (p_job,'channel_create',p_root,next_generation);
  end if;
end;
$$;
