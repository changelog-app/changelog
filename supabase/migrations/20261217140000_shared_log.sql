create table public.logs (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users on delete cascade,
  practice boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.members (
  log_id uuid references public.logs on delete cascade,
  user_id uuid references auth.users on delete cascade,
  caregiver_id uuid not null,
  display_name text not null check (length(display_name) between 1 and 40),
  role text not null check (role in ('owner', 'member')),
  status text not null check (status in ('pending', 'active')),
  created_at timestamptz not null default now(),
  primary key (log_id, user_id),
  unique (log_id, caregiver_id)
);

create table public.invites (
  id uuid primary key default gen_random_uuid(),
  log_id uuid not null references public.logs on delete cascade,
  code_hash bytea not null unique,
  expires_at timestamptz not null,
  -- Account erasure removes a spent invite; it must never become usable again.
  consumed_by uuid references auth.users on delete cascade
);

create table public.events (
  log_id uuid references public.logs on delete cascade,
  id uuid,
  line text not null check (octet_length(line) <= 4096),
  type text not null,
  at_ms bigint not null,
  by_caregiver uuid,
  hlc_w bigint not null,
  hlc_c integer not null,
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  primary key (log_id, id)
);
create index events_log_created on public.events (log_id, created_at);

create table public.devices (
  id uuid primary key,
  log_id uuid not null,
  user_id uuid not null,
  apns_token text,
  pts_token text,
  widget_token text,
  widget_key_hash bytea unique check (octet_length(widget_key_hash) = 32),
  last_bg_push_at timestamptz,
  bg_dirty boolean not null default false,
  updated_at timestamptz not null default now(),
  foreign key (log_id, user_id) references public.members on delete cascade
);

create table public.activity_tokens (
  device_id uuid references public.devices on delete cascade,
  session_id uuid,
  token text not null,
  primary key (device_id, session_id)
);

create table public.summary (
  log_id uuid primary key references public.logs on delete cascade,
  last_feed_at_ms bigint,
  last_diaper_at_ms bigint,
  nursing_since_ms bigint,
  nursing_by uuid,
  hlc_w bigint not null,
  hlc_c integer not null,
  updated_at timestamptz not null default now()
);

create table public.push_jobs (
  event_id uuid primary key,
  log_id uuid not null references public.logs on delete cascade,
  state text not null default 'pending',
  attempts integer not null default 0,
  lease_until timestamptz,
  created_at timestamptz not null default now()
);

create table public.push_deliveries (
  id bigserial primary key,
  event_id uuid not null references public.push_jobs on delete cascade,
  device_id uuid references public.devices on delete cascade,
  kind text not null check (kind in (
    'background', 'widget', 'la_start', 'la_update', 'la_end', 'channel_create', 'channel_delete'
  )),
  state text not null default 'pending',
  attempts integer not null default 0,
  last_status integer,
  last_reason text,
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  unique (event_id, device_id, kind)
);

create table public.la_sessions (
  log_id uuid references public.logs on delete cascade,
  start_id uuid,
  channel_id text,
  state text not null check (state in ('open', 'ended')),
  started_at_ms bigint not null,
  started_by uuid,
  created_at timestamptz not null default now(),
  ended_at timestamptz,
  channel_deleted_at timestamptz,
  primary key (log_id, start_id)
);

alter table public.logs enable row level security;
alter table public.members enable row level security;
alter table public.invites enable row level security;
alter table public.events enable row level security;
alter table public.devices enable row level security;
alter table public.activity_tokens enable row level security;
alter table public.summary enable row level security;
alter table public.push_jobs enable row level security;
alter table public.push_deliveries enable row level security;
alter table public.la_sessions enable row level security;

revoke all on public.logs, public.members, public.invites, public.events, public.devices,
  public.activity_tokens, public.summary, public.push_jobs, public.push_deliveries, public.la_sessions
  from public, anon, authenticated;
revoke all on sequence public.push_deliveries_id_seq from public, anon, authenticated;
grant select, insert, update, delete on public.logs, public.members, public.invites, public.events,
  public.devices, public.activity_tokens, public.summary, public.push_jobs, public.push_deliveries,
  public.la_sessions to service_role;
grant usage on sequence public.push_deliveries_id_seq to service_role;

create function public.is_member(log uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.members m
    where m.log_id = $1 and m.user_id = auth.uid() and m.status = 'active'
  );
$$;

create function public.read_event_line() returns trigger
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
    select 1 from public.members m
    where m.log_id = new.log_id and m.user_id = auth.uid()
      and m.status = 'active' and m.caregiver_id = new.by_caregiver
  ) then
    raise exception 'Active caregiver required' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger read_event_line before insert on public.events
  for each row execute function public.read_event_line();

create policy member_read on public.logs for select to authenticated using (public.is_member(id));
create policy owner_delete on public.logs for delete to authenticated using (owner_id = auth.uid());
grant select, delete on public.logs to authenticated;

create policy member_read on public.members for select to authenticated
  using (user_id = auth.uid() or public.is_member(log_id));
create policy own_name on public.members for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy leave_or_remove on public.members for delete to authenticated using (
  role = 'member' and (user_id = auth.uid() or exists (
    select 1 from public.logs l where l.id = log_id and l.owner_id = auth.uid()
  ))
);
grant select, delete, update (display_name) on public.members to authenticated;

create policy member_read on public.events for select to authenticated using (public.is_member(log_id));
create policy member_append on public.events for insert to authenticated
  with check (public.is_member(log_id) and created_by = auth.uid());
grant select, insert (log_id, line) on public.events to authenticated;

create policy own_device on public.devices for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.is_member(log_id));
grant select, delete, insert (id, log_id, user_id, apns_token, pts_token, widget_token),
  update (apns_token, pts_token, widget_token) on public.devices to authenticated;

create function public.stamp_device_update() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
create trigger stamp_device_update before update on public.devices
  for each row execute function public.stamp_device_update();

create policy own_token on public.activity_tokens for all to authenticated using (
  exists (select 1 from public.devices d where d.id = device_id and d.user_id = auth.uid())
);
grant select, delete, insert (device_id, session_id, token), update (token) on public.activity_tokens to authenticated;

create policy member_read on public.summary for select to authenticated using (public.is_member(log_id));
grant select on public.summary to authenticated;

create function public.create_log(display_name text, caregiver_id uuid, practice boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  new_log uuid;
begin
  if caller is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  insert into public.logs (owner_id, practice) values (caller, $3) returning id into new_log;
  insert into public.members (log_id, user_id, caregiver_id, display_name, role, status)
    values (new_log, caller, $2, $1, 'owner', 'active');
  return new_log;
end;
$$;

create function public.create_invite(log_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  code text;
begin
  if auth.uid() is null or not exists (
    select 1 from public.logs l where l.id = $1 and l.owner_id = auth.uid()
  ) then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  code := encode(extensions.gen_random_bytes(16), 'hex');
  insert into public.invites (log_id, code_hash, expires_at)
    values ($1, sha256(convert_to(code, 'UTF8')), clock_timestamp() + interval '10 minutes');
  return code;
end;
$$;

create function public.accept_invite(code text, display_name text, caregiver_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  invite public.invites%rowtype;
begin
  if caller is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  select i.* into invite from public.invites i
    where i.code_hash = sha256(convert_to($1, 'UTF8')) for update;
  if not found or invite.consumed_by is not null or invite.expires_at <= clock_timestamp()
    or exists (select 1 from public.members m where m.log_id = invite.log_id and m.user_id = caller) then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;
  insert into public.members (log_id, user_id, caregiver_id, display_name, role, status)
    values (invite.log_id, caller, $3, $2, 'member', 'pending');
  update public.invites set consumed_by = caller where id = invite.id;
  return invite.log_id;
end;
$$;

create function public.approve_member(log_id uuid, user_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.logs l where l.id = $1 and l.owner_id = auth.uid()
  ) then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  update public.members m set status = 'active'
    where m.log_id = $1 and m.user_id = $2 and m.status = 'pending';
  if not found then
    raise exception 'Pending member required' using errcode = '22023';
  end if;
end;
$$;

create function public.put_summary(log_id uuid, fields jsonb, hlc_w bigint, hlc_c integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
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

create function public.register_widget_key(device_id uuid, key_hash bytea) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if octet_length(key_hash) is distinct from 32 then
    raise exception 'SHA-256 digest required' using errcode = '22023';
  end if;
  update public.devices d set widget_key_hash = $2
    where d.id = $1 and d.user_id = auth.uid() and public.is_member(d.log_id);
  if not found then
    raise exception 'Own device required' using errcode = '42501';
  end if;
end;
$$;

revoke all on function public.read_event_line(), public.stamp_device_update(), public.is_member(uuid),
  public.create_log(text, uuid, boolean), public.create_invite(uuid), public.accept_invite(text, text, uuid),
  public.approve_member(uuid, uuid), public.put_summary(uuid, jsonb, bigint, integer),
  public.register_widget_key(uuid, bytea) from public, anon, authenticated;
grant execute on function public.is_member(uuid), public.create_log(text, uuid, boolean),
  public.create_invite(uuid), public.accept_invite(text, text, uuid), public.approve_member(uuid, uuid),
  public.put_summary(uuid, jsonb, bigint, integer), public.register_widget_key(uuid, bytea) to authenticated;

alter publication supabase_realtime add table public.events;
