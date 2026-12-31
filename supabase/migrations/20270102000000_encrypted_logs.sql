-- A place for shared logs the server can't read (ADR 0028). Nobody can call or read anything new here before the
-- switch, supabase/tests/encrypted_switch.psql, opens it. Until then no encrypted log can exist, so today's tables
-- and functions stay as they are.

-- For migrations: takes these tables all at once or none. A request can hold one and wait for another. Then this lets
-- go of what it has and tries again, so that neither ends in a deadlock.
create function membership_private.lock_at_once(variadic tables regclass[]) returns void
language plpgsql set search_path = '' as $$
declare
  before text := current_setting('lock_timeout');
begin
  for turn in 1..200 loop
    begin
      perform set_config('lock_timeout', '200ms', true);
      execute format('lock table %s in access exclusive mode', (select string_agg(t::text, ', ') from unnest(tables) t));
      perform set_config('lock_timeout', before, true);
      return;
    exception when lock_not_available then
      continue;
    end;
  end loop;
  raise exception 'Tables stay busy' using errcode = '55P03';
end;
$$;
revoke all on function membership_private.lock_at_once(regclass[]) from public, anon, authenticated, service_role;

-- 1. Tables. A log with a key check is encrypted. What phones store is a box: version 1, then bytes only the log's
--    key opens, in one of a few sizes. Lengths: content size + 29 (version, nonce, tag).

-- One ID per account, kept until the account is deleted. Entries carry it, inside the boxes. First, because deleting
-- an account goes the same way: account, then logs.
create table membership_private.caregivers (
  user_id uuid primary key references auth.users on delete cascade,
  caregiver_id uuid not null unique
);
do $$ begin perform membership_private.lock_at_once('public.logs', 'public.members'); end $$;
alter table public.logs
  add column key_check bytea constraint key_check_size check (octet_length(key_check) = 32),
  -- There or gone, never ended.
  add constraint encrypted_log check (key_check is null or (not practice and ended_at is null));
alter table public.members
  add column name_box bytea
    constraint name_box_shape check (substr(name_box, 1, 1) = '\x01' and octet_length(name_box) = 285),
  -- Nobody can put a readable name beside it.
  add constraint name_in_box check (name_box is null or display_name = '-');

create table public.uploads (
  log_id uuid not null references public.logs on delete cascade,
  id uuid not null,
  box bytea not null constraint upload_shape
    check (substr(box, 1, 1) = '\x01' and octet_length(box) in (2077, 8221, 32797, 131101, 524317)),
  -- Whose limit it counts for. Like events.created_by, it outlives the account.
  created_by uuid not null,
  created_at timestamptz not null,
  primary key (log_id, id),
  -- The order they were stored in.
  unique (log_id, created_at)
);
create table public.widget_boxes (
  log_id uuid primary key,
  box bytea not null constraint widget_box_shape check (substr(box, 1, 1) = '\x01' and octet_length(box) = 8221),
  -- The newest upload it covers.
  through uuid not null,
  -- Who stored the log's first one. It counts for them, later ones only replace it.
  created_by uuid not null,
  foreign key (log_id, through) references public.uploads on delete cascade
);
-- Encrypted bytes don't get smaller.
alter table public.uploads alter column box set storage external;
alter table public.widget_boxes alter column box set storage external;

alter table public.uploads enable row level security;
alter table public.widget_boxes enable row level security;
alter table membership_private.caregivers enable row level security;
revoke all on public.uploads, public.widget_boxes, membership_private.caregivers
  from public, anon, authenticated, service_role;
-- Rights on a table cover its new columns. No Edge Function writes these two, only the functions here do.
revoke insert, update on public.logs, public.members from service_role;
create policy member_read on public.uploads for select to authenticated using (public.is_member(log_id));

create trigger count_stored after insert on public.uploads referencing new table as changed
  for each statement execute function membership_private.count_stored('created_by', 'box');
create trigger uncount_stored after delete on public.uploads referencing old table as changed
  for each statement execute function membership_private.count_stored('created_by', 'box');
create trigger count_stored after insert on public.widget_boxes referencing new table as changed
  for each statement execute function membership_private.count_stored('created_by', 'box');
create trigger uncount_stored after delete on public.widget_boxes referencing old table as changed
  for each statement execute function membership_private.count_stored('created_by', 'box');

-- 2. Helpers
-- The tables check the same. An error from there would repeat the row, in the answer and in the server's log.
create function membership_private.check_box(box bytea, variadic sizes integer[]) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if (substr(box, 1, 1) = '\x01' and octet_length(box) = any(sizes)) is not true then
    raise exception 'Invalid box' using errcode = '23514';
  end if;
end;
$$;

create function membership_private.in_encrypted_log(log uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (select from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = $1 and m.user_id = auth.uid() and m.status = 'active' and l.key_check is not null);
$$;

-- What a phone learns about a log its account is in.
create function membership_private.own_log(log uuid, account uuid) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('log_id', l.id, 'key_check', l.key_check, 'caregiver_id', m.caregiver_id,
      'started_at_ms', floor(extract(epoch from l.created_at) * 1000)::bigint,
      -- A name opens only together with its account.
      'others', coalesce((
        select jsonb_agg(jsonb_build_object('user_id', o.user_id, 'name_box', o.name_box)
          order by o.role = 'owner' desc, o.created_at, o.user_id)
        from public.members o where o.log_id = l.id and o.user_id <> m.user_id and o.status = 'active'), '[]'))
    from public.logs l join public.members m on m.log_id = l.id
    where l.id = $1 and m.user_id = $2 and m.status = 'active' and l.key_check is not null;
$$;

-- The account's ID, made if there is none. The lock lets one account start or join one log at a time.
create function membership_private.lock_caregiver(account uuid) returns uuid
language plpgsql set search_path = '' as $$
declare
  own uuid;
begin
  insert into membership_private.caregivers(user_id, caregiver_id) values ($1, gen_random_uuid())
    on conflict do nothing;
  select c.caregiver_id into strict own from membership_private.caregivers c where c.user_id = $1 for update;
  return own;
end;
$$;

-- Ties a phone to its log, so that it finds it again after a lost answer. A log that is gone has no nonces.
create function membership_private.bind_phone(log uuid, account uuid, device_nonce uuid) returns void
language plpgsql set search_path = '' as $$
begin
  insert into membership_private.device_recovery(log_id, user_id, nonce_hash, practice)
    values ($1, $2, sha256(uuid_send($3)), false) on conflict do nothing;
  if not found and not exists (select from membership_private.device_recovery r where r.log_id = $1
      and r.user_id = $2 and not r.practice and r.nonce_hash = sha256(uuid_send($3))) then
    raise exception 'Already used' using errcode = '23505';
  end if;
end;
$$;

-- One writer per log at a time, so that the order of uploads is the order they become visible in. The rows come before
-- the queue: who waits for a deletion or for their own removal holds up nobody. A phone that registers only shares
-- both rows, so nobody waits for it.
create function membership_private.lock_uploads(log uuid) returns void
language plpgsql set search_path = '' as $$
begin
  -- Check first, so an outsider can't hold up a log, and again after waiting.
  if membership_private.in_encrypted_log($1) then
    perform from public.logs l where l.id = $1 for key share;
    perform from public.members m where m.log_id = $1 and m.user_id = auth.uid() for key share;
    perform pg_advisory_xact_lock(hashtextextended('uploads:' || $1::text, 0));
  end if;
  if not membership_private.in_encrypted_log($1) then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
end;
$$;

create function membership_private.store_widget_box(log uuid, through uuid, box bytea) returns void
language plpgsql set search_path = '' as $$
begin
  insert into public.widget_boxes(log_id, through, box, created_by) values ($1, $2, $3, auth.uid())
    on conflict on constraint widget_boxes_pkey do update set through = excluded.through, box = excluded.box;
  perform push_private.mark(array[$1], false);
end;
$$;

-- 3. Starting, joining, looking
-- The same request again finds the log it started: the first answer may have been lost.
create function public.start_log(log_id uuid, key_check bytea, name_box bytea, device_nonce uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  if $1 is null or $4 is null then
    raise exception 'Missing value' using errcode = '22004';
  end if;
  if octet_length($2) is distinct from 32 then
    raise exception 'Invalid key check' using errcode = '23514';
  end if;
  perform membership_private.check_box($3, 285);
  insert into public.logs(id, owner_id, key_check) values ($1, caller, $2) on conflict (id) do nothing;
  if found then
    insert into public.members(log_id, user_id, caregiver_id, display_name, name_box, role, status)
      values ($1, caller, membership_private.lock_caregiver(caller), '-', $3, 'owner', 'active');
    perform membership_private.bind_phone($1, caller, $4);
  elsif not exists (select from public.logs l join membership_private.device_recovery r on r.log_id = l.id
      where l.id = $1 and l.owner_id = caller and l.key_check = $2
        and r.user_id = caller and r.nonce_hash = sha256(uuid_send($4))) then
    raise exception 'Already used' using errcode = '23505';
  end if;
  return membership_private.own_log($1, caller);
end;
$$;

-- Used, expired, unknown and codes of readable logs: one refusal.
create function public.look_at_invite(code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
  answer jsonb;
begin
  select jsonb_build_object('log_id', l.id, 'key_check', l.key_check, 'name_box', m.name_box) into answer
    from public.invites i join public.logs l on l.id = i.log_id
    left join public.members m on m.log_id = l.id and m.user_id = caller
    where i.code_hash = sha256(convert_to($1, 'UTF8')) and l.key_check is not null
      and i.consumed_by is null and i.expires_at > clock_timestamp();
  if answer is null then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;
  return answer;
end;
$$;

create function public.join_log(code text, name_box bytea, device_nonce uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
  joined uuid;
  own uuid;
  came_before boolean;
begin
  if $3 is null then
    raise exception 'Missing value' using errcode = '22004';
  end if;
  perform membership_private.check_box($2, 285);
  -- Log, own row, account, code. A deletion starts with the log, a removal with the row and goes on to the codes.
  select l.id into joined from public.logs l join public.invites i on i.log_id = l.id
    where i.code_hash = sha256(convert_to($1, 'UTF8')) and l.key_check is not null for key share of l;
  perform from public.members m where m.log_id = joined and m.user_id = caller for key share;
  if joined is not null then
    own := membership_private.lock_caregiver(caller);
  end if;
  came_before := exists (select from public.invites i where i.log_id = joined and i.consumed_by = caller);
  update public.invites i set consumed_by = caller where i.log_id = joined
    and i.code_hash = sha256(convert_to($1, 'UTF8')) and i.consumed_by is null and i.expires_at > clock_timestamp();
  if not found then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;
  if not exists (select from public.members m where m.log_id = joined and m.user_id = caller) then
    -- Someone who comes back is new here: a phone from before must not slip in under the old ID.
    if came_before then
      own := gen_random_uuid();
      update membership_private.caregivers c set caregiver_id = own where c.user_id = caller;
    end if;
    insert into public.members(log_id, user_id, caregiver_id, display_name, name_box, role, status)
      values (joined, caller, own, '-', $2, 'member', 'active');
  end if;
  perform membership_private.bind_phone(joined, caller, $3);
  return membership_private.own_log(joined, caller);
end;
$$;

create function public.my_logs() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  return (select coalesce(jsonb_agg(membership_private.own_log(l.id, caller) order by l.created_at desc, l.id), '[]')
    from public.logs l join public.members m on m.log_id = l.id
    where m.user_id = caller and m.status = 'active' and l.key_check is not null);
end;
$$;

create function public.my_log_by_nonce(device_nonce uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  return (select membership_private.own_log(r.log_id, caller) from membership_private.device_recovery r
    where r.user_id = caller and not r.practice and r.nonce_hash = sha256(uuid_send($1)));
end;
$$;

create function public.log_status(log_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := membership_private.apple_caller();
begin
  return jsonb_build_object('log_id', $1, 'status', coalesce((
    select case m.role when 'owner' then 'owner' else 'active' end
      from public.members m join public.logs l on l.id = m.log_id
      where m.log_id = $1 and m.user_id = caller and m.status = 'active' and l.key_check is not null), 'removed'));
end;
$$;

create function public.log_people(log_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not membership_private.in_encrypted_log($1) then
    raise exception 'Active membership required' using errcode = '42501';
  end if;
  return jsonb_build_object('log_id', $1, 'people', (
    select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'caregiver_id', m.caregiver_id, 'role', m.role,
        'name_box', m.name_box) order by m.role = 'owner' desc, m.created_at, m.user_id)
      from public.members m where m.log_id = $1 and m.status = 'active'));
end;
$$;

-- 4. Uploads and widget boxes
-- `seen` is the newest upload the phone had, null for none. Only then does its widget box cover this one.
create function public.add_upload(log_id uuid, id uuid, box bytea, seen uuid, widget_box bytea) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  newest uuid;
  newest_at timestamptz;
  covers boolean;
begin
  perform membership_private.lock_uploads($1);
  if $2 is null then
    raise exception 'Missing value' using errcode = '22004';
  end if;
  if exists (select from public.uploads u where u.log_id = $1 and u.id = $2) then
    return jsonb_build_object('log_id', $1, 'id', $2, 'upload', 'there', 'widget_box', 'not_taken');
  end if;
  perform membership_private.check_box($3, 2077, 8221, 32797, 131101, 524317);
  if $5 is not null then
    perform membership_private.check_box($5, 8221);
  end if;
  select u.id, u.created_at into newest, newest_at from public.uploads u
    where u.log_id = $1 order by u.created_at desc limit 1;
  insert into public.uploads(log_id, id, box, created_by, created_at)
    values ($1, $2, $3, auth.uid(), greatest(clock_timestamp(), newest_at + interval '1 microsecond'));
  perform push_private.mark(array[$1], true);
  covers := $5 is not null and $4 is not distinct from newest;
  if covers then
    begin
      perform membership_private.store_widget_box($1, $2, $5);
    exception when program_limit_exceeded then
      -- A log's first widget box counts too. No room for it is no reason to lose the save.
      covers := false;
    end;
  end if;
  return jsonb_build_object('log_id', $1, 'id', $2, 'upload', 'stored',
    'widget_box', case when covers then 'taken' else 'not_taken' end);
end;
$$;

create function public.put_widget_box(log_id uuid, through uuid, box bytea) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  newest uuid;
  answer text;
begin
  perform membership_private.lock_uploads($1);
  perform membership_private.check_box($3, 8221);
  select u.id into newest from public.uploads u where u.log_id = $1 order by u.created_at desc limit 1;
  if newest is null or $2 is distinct from newest then
    answer := 'behind';
  elsif exists (select from public.widget_boxes w where w.log_id = $1 and w.through = $2) then
    answer := 'covered';
  else
    perform membership_private.store_widget_box($1, $2, $3);
    answer := 'taken';
  end if;
  return jsonb_build_object('log_id', $1, 'widget_box', answer);
end;
$$;

-- For the widget-summary function. Null: no phone in an encrypted log has this key.
create function public.read_widget_box(key_hash bytea) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('upload_id', u.id,
      'uploaded_at_ms', floor(extract(epoch from u.created_at) * 1000)::bigint,
      'box', (select w.box from public.widget_boxes w where w.log_id = d.log_id and w.through = u.id))
    from public.devices d
    join public.members m on (m.log_id, m.user_id) = (d.log_id, d.user_id) and m.status = 'active'
    join public.logs l on l.id = d.log_id and l.key_check is not null
    left join lateral (select n.id, n.created_at from public.uploads n where n.log_id = d.log_id
      order by n.created_at desc limit 1) u on true
    where d.widget_key_hash = $1;
$$;

revoke all on function membership_private.check_box(bytea, integer[]), membership_private.in_encrypted_log(uuid),
  membership_private.own_log(uuid, uuid), membership_private.lock_caregiver(uuid),
  membership_private.bind_phone(uuid, uuid, uuid), membership_private.lock_uploads(uuid),
  membership_private.store_widget_box(uuid, uuid, bytea),
  public.start_log(uuid, bytea, bytea, uuid), public.look_at_invite(text), public.join_log(text, bytea, uuid),
  public.my_logs(), public.my_log_by_nonce(uuid), public.log_status(uuid), public.log_people(uuid),
  public.add_upload(uuid, uuid, bytea, uuid, bytea), public.put_widget_box(uuid, uuid, bytea),
  public.read_widget_box(bytea)
  from public, anon, authenticated, service_role;

-- 5. Pushes no longer look at an entry. The `push` function reads only the lease.
create or replace function public.push_lease(p_job uuid) returns jsonb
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
  return jsonb_build_object('lease', j.lease, 'planned', j.planned, 'log_id', j.log_id);
end;
$$;
