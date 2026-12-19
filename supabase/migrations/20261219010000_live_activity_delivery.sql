-- Keep the current generation on the session. A reopened session never reuses
-- its previous channel, even while the previous dismissal is still visible.
alter table public.la_sessions
  add column generation uuid not null default gen_random_uuid(),
  add column reopen_event uuid,
  add column starter_user uuid,
  add column audience jsonb not null default '[]';
alter table public.push_deliveries
  add column la_root uuid,
  add column la_generation uuid,
  add column la_start_ms bigint,
  add column la_end_ms bigint,
  add column la_deleted boolean;
create unique index push_one_broadcast on public.push_deliveries(event_id,kind) where device_id is null;

create table push_private.retired_channels (
  generation uuid primary key,
  log_id uuid not null references public.logs on delete cascade,
  channel_id text not null,
  ended_at timestamptz not null,
  audience jsonb not null,
  cleanup_job uuid,
  channel_deleted_at timestamptz,
  retry_after timestamptz not null default '-infinity'
);
create index retired_channels_due on push_private.retired_channels(retry_after,ended_at) where channel_deleted_at is null;

-- Read just this entry's immutable history, including undos addressed to a
-- stop instead of its start. Return one JSON value, not a capped REST page.
create index events_live_start on public.events(log_id, lower(line::jsonb->>'start'))
  where type in ('nursingSwitch','nursingStop','pumpStop') and length(line::jsonb->>'start') = 36;
create index events_live_stop on public.events(log_id, lower(line::jsonb->>'stop'))
  where type in ('stopUndone','pumpAmount') and length(line::jsonb->>'stop') = 36;
create index events_live_entry on public.events(log_id, lower(line::jsonb->>'entry'))
  where type = 'correction' and length(line::jsonb->>'entry') = 36;

create function public.push_activity_history(p_log uuid,p_root uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with children as (
    select id,line,type from public.events where log_id=p_log and
      type in ('nursingSwitch','nursingStop','pumpStop') and length(line::jsonb->>'start')=36
      and lower(line::jsonb->>'start')=p_root::text
  ), history as (
    select line from public.events where log_id=p_log and id=p_root
    union all select line from children
    union all select line from public.events where log_id=p_log and type='correction'
      and length(line::jsonb->>'entry')=36 and lower(line::jsonb->>'entry')=p_root::text
    union all select line from public.events where log_id=p_log and type in ('stopUndone','pumpAmount')
      and length(line::jsonb->>'stop')=36 and lower(line::jsonb->>'stop') in
      (select id::text from children where type in ('nursingStop','pumpStop') union all select p_root::text)
  )
  select coalesce(jsonb_agg(line),'[]') from history;
$$;

create function public.push_activity_plan(p_job uuid,p_lease uuid,p_force boolean,p_widget boolean,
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
    and exists (select from public.logs where id=j.log_id and practice);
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
    insert into public.la_sessions(log_id,start_id,generation,reopen_event,state,started_at_ms,started_by,starter_user)
      values (j.log_id,p_root,next_generation,p_reopen,'open',p_start,root.by_caregiver,owner_user)
      on conflict (log_id,start_id) do update set generation=next_generation, reopen_event=p_reopen,
        state='open', started_at_ms=p_start, starter_user=owner_user, channel_id=null, channel_deleted_at=null,
        ended_at=null, audience='[]';
    insert into public.push_deliveries(event_id,kind,la_root,la_generation)
      values (p_job,'channel_create',p_root,next_generation);
  end if;
end;
$$;

create function public.push_activity_validate(p_id bigint,p_lease uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs;
  d public.push_deliveries;
  s public.la_sessions;
  r push_private.retired_channels;
  token text;
  channel text;
  subscribers jsonb;
  eligible boolean;
begin
  select * into d from public.push_deliveries where id=p_id;
  j := push_private.lock_job(d.event_id,p_lease);
  select * into d from public.push_deliveries where id=p_id and state='sending' and claim_lease=p_lease;
  if not found or j.event_id is null then return null; end if;
  select * into s from public.la_sessions where log_id=j.log_id and start_id=d.la_root and generation=d.la_generation;
  select * into r from push_private.retired_channels where log_id=j.log_id and generation=d.la_generation;
  channel := coalesce(s.channel_id,r.channel_id);
  eligible := case d.kind
    when 'channel_create' then s.state='open' and channel is null
    when 'channel_delete' then r.cleanup_job=d.event_id and r.channel_deleted_at is null
    when 'la_start' then s.state='open' and channel is not null
    when 'la_update' then s.state='open' and d.la_start_ms=s.started_at_ms
    when 'la_end' then s.state='ended' or r.generation is not null
    else false end;
  if eligible and d.device_id is not null then
    select case d.kind when 'la_start' then dev.pts_token else t.token end into token
      from public.devices dev join public.members m on (m.log_id,m.user_id)=(dev.log_id,dev.user_id)
      left join public.activity_tokens t on (t.device_id,t.session_id)=(dev.id,d.la_root)
      where dev.id=d.device_id and dev.user_id=d.recipient and dev.log_id=j.log_id and m.status='active';
    eligible := sha256(convert_to(token,'UTF8'))=d.token_hash;
  elsif eligible and d.kind in ('la_update','la_end') then
    subscribers := coalesce(s.audience,r.audience);
    -- A channel cannot evict one subscriber. Stop broadcasting if any phone
    -- that received its ID has since lost access to this log.
    eligible := channel is not null and not exists (
      select from jsonb_to_recordset(subscribers) a(device_id uuid,recipient uuid)
      where not exists (select from public.devices dev join public.members m
        on (m.log_id,m.user_id)=(dev.log_id,dev.user_id) where dev.id=a.device_id
        and dev.user_id=a.recipient and dev.log_id=j.log_id and m.status='active'));
  end if;
  if eligible then
    return jsonb_build_object('token',token,'channel',channel,'session',d.la_root,'by',s.started_by,
      'start',coalesce(d.la_start_ms,s.started_at_ms),'end',d.la_end_ms,'deleted',d.la_deleted);
  end if;
  update public.push_deliveries set state='dropped',last_reason='DestinationChanged' where id=p_id;
  return null;
end;
$$;

create function public.push_activity_finish(p_id bigint,p_lease uuid,p_status integer,p_reason text,p_channel text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  j public.push_jobs;
  d public.push_deliveries;
  s public.la_sessions;
  accepted boolean;
begin
  select * into d from public.push_deliveries where id=p_id;
  j := push_private.lock_job(d.event_id,p_lease);
  select * into d from public.push_deliveries where id=p_id and state='sending' and claim_lease=p_lease;
  if j.event_id is null or not found then return; end if;
  accepted := case d.kind when 'channel_create' then p_status=201 and nullif(p_channel,'') is not null
    when 'channel_delete' then p_status=204 or (p_status=400 and p_reason='ChannelNotRegistered')
    else p_status=200 end;
  update public.push_deliveries set state=case when accepted then 'sent' when p_status is null or
    (d.kind='channel_create' and p_status=201) then 'unknown'
    when p_status in (429,500,503) then 'pending' else 'dropped' end,
    last_status=p_status,last_reason=p_reason,sent_at=case when accepted then clock_timestamp() end where id=p_id;
  if accepted and d.kind='channel_create' then
    perform pg_advisory_xact_lock(hashtextextended(j.log_id::text || d.la_root::text,0));
    select * into s from public.la_sessions where log_id=j.log_id and start_id=d.la_root
      and generation=d.la_generation for update;
    if s.state='open' then
      insert into public.push_deliveries(event_id,kind,la_root,la_generation,device_id,recipient,token_hash)
        select d.event_id,'la_start',d.la_root,d.la_generation,dev.id,dev.user_id,sha256(convert_to(dev.pts_token,'UTF8'))
        from public.devices dev join public.members m on (m.log_id,m.user_id)=(dev.log_id,dev.user_id)
        where dev.log_id=j.log_id and dev.user_id<>s.starter_user and dev.pts_token is not null and m.status='active';
      update public.la_sessions set channel_id=p_channel,audience=(select coalesce(jsonb_agg(
        jsonb_build_object('device_id',x.device_id,'recipient',x.recipient)),'[]')
        from public.push_deliveries x where x.event_id=d.event_id and x.kind='la_start')
        where generation=d.la_generation and log_id=j.log_id and start_id=d.la_root;
    else
      -- Stop/undo may have won the race with Apple's create response.
      insert into push_private.retired_channels(generation,log_id,channel_id,ended_at,audience) values
        (d.la_generation,j.log_id,p_channel,coalesce(s.ended_at,now()),'[]');
      update public.la_sessions set channel_id=p_channel where generation=d.la_generation and log_id=j.log_id and start_id=d.la_root;
    end if;
  elsif accepted and d.kind='channel_delete' then
    update push_private.retired_channels set channel_deleted_at=now() where generation=d.la_generation;
    update public.la_sessions set channel_deleted_at=now() where log_id=j.log_id and generation=d.la_generation;
  elsif (p_status=400 and p_reason='BadDeviceToken') or (p_status=410 and p_reason='Unregistered') then
    if d.kind='la_start' then
      update public.devices set pts_token=null where id=d.device_id and log_id=j.log_id and user_id=d.recipient
        and sha256(convert_to(pts_token,'UTF8'))=d.token_hash;
    elsif d.kind in ('la_update','la_end') and d.device_id is not null then
      merge into public.activity_tokens t using public.devices dev on
        (t.device_id=dev.id and dev.log_id=j.log_id and dev.user_id=d.recipient and dev.id=d.device_id
        and t.session_id=d.la_root and sha256(convert_to(t.token,'UTF8'))=d.token_hash)
        when matched then delete;
    end if;
  end if;
end;
$$;

create function public.push_channels() returns setof uuid
language plpgsql security definer set search_path = '' as $$
declare
  r push_private.retired_channels;
  job uuid;
begin
  for r in select * from push_private.retired_channels where channel_deleted_at is null and retry_after<=now()
      and ended_at < now() - interval '12 hours' order by ended_at limit 100 for update skip locked loop
    job := gen_random_uuid();
    insert into public.push_jobs(event_id,log_id,planned) values (job,r.log_id,true);
    insert into public.push_deliveries(event_id,kind,la_generation) values (job,'channel_delete',r.generation);
    -- Channel removal is idempotent. Allow a fresh cleanup job after backoff,
    -- past the original ten-minute send window, even if its response was lost.
    update push_private.retired_channels set cleanup_job=job,retry_after=now()+interval '1 hour' where generation=r.generation;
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
  if exists (select from public.devices d join public.members m on (m.log_id,m.user_id)=(d.log_id,d.user_id)
    where m.status='active' and d.bg_dirty and d.apns_token is not null and d.last_bg_push_at <= now() - interval '20 minutes')
    then perform push_private.wake('{"sweep":"dirty"}'); end if;
  if exists (select from push_private.retired_channels where channel_deleted_at is null and retry_after<=now()
    and ended_at < now() - interval '12 hours')
    then perform push_private.wake('{"sweep":"channels"}'); end if;
end;
$$;

revoke all on function public.push_activity_history(uuid,uuid),public.push_activity_plan(uuid,uuid,boolean,boolean,uuid,integer,bigint,bigint,uuid,bigint),
  public.push_activity_validate(bigint,uuid),public.push_activity_finish(bigint,uuid,integer,text,text),public.push_channels()
  from public,anon,authenticated;
grant execute on function public.push_activity_history(uuid,uuid),public.push_activity_plan(uuid,uuid,boolean,boolean,uuid,integer,bigint,bigint,uuid,bigint),
  public.push_activity_validate(bigint,uuid),public.push_activity_finish(bigint,uuid,integer,text,text),public.push_channels()
  to service_role;
