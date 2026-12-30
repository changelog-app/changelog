-- One birth date and one sex per shared log. They are not entries: older apps never see them, and
-- the row says nothing about who set them. Deleted with the log.
create table public.birth_details (
  log_id uuid primary key references public.logs(id) on delete cascade,
  revision bigint not null check (revision > 0),
  -- Each field holds its last change. No ID: never set. An ID without a value: removed.
  birth_date date,
  birth_date_id uuid,
  birth_date_wall bigint,
  birth_date_counter bigint,
  birth_date_seen uuid,
  sex text check (sex in ('female', 'male')),
  sex_id uuid,
  sex_wall bigint,
  sex_counter bigint,
  sex_seen uuid,
  check (num_nonnulls(birth_date_id, birth_date_wall, birth_date_counter) in (0, 3)),
  check (num_nonnulls(sex_id, sex_wall, sex_counter) in (0, 3)),
  check (birth_date_id is not null or num_nonnulls(birth_date, birth_date_seen) = 0),
  check (sex_id is not null or num_nonnulls(sex, sex_seen) = 0)
);

alter table public.birth_details enable row level security;
revoke all on public.birth_details from public, anon, authenticated;
create policy member_read on public.birth_details for select to authenticated using (public.is_member(log_id));
grant select on public.birth_details to authenticated;

-- A removal gives way only to a value whose phone had seen that removal. Otherwise the later change wins.
create function membership_private.takes_birth_detail(
  current_id uuid, current_removed boolean, current_seen uuid, current_wall bigint, current_counter bigint,
  id uuid, removed boolean, seen uuid, wall bigint, counter bigint
) returns boolean language sql immutable set search_path = '' as $$
  select case
    when $1 is null then true
    when $6 = $1 then false
    when $2 and $7 then false
    when $2 then coalesce($8 = $1, false)
    when $7 then coalesce($3 <> $6, true)
    else ($9, $10, $6) > ($4, $5, $1)
  end;
$$;
revoke all on function membership_private.takes_birth_detail(
  uuid, boolean, uuid, bigint, bigint, uuid, boolean, uuid, bigint, bigint) from public, anon, authenticated;

-- changes: {"birth_date": {"id", "value", "wall", "counter", "seen"}, "sex": {...}}, each field optional.
-- agreed_revision: the row a caregiver saw when agreeing to share, 0 for none. Another row by now takes nothing.
create function public.put_birth_details(log_id uuid, changes jsonb, agreed_revision bigint default null)
returns public.birth_details
language plpgsql security definer set search_path = '' as $$
declare
  saved public.birth_details;
  before public.birth_details;
  change jsonb;
  stamp bigint;
  latest bigint := floor(extract(epoch from clock_timestamp()) * 1000);
begin
  if auth.uid() is null or not public.is_member($1) then
    raise exception 'Membership required' using errcode = '42501';
  end if;
  -- One write at a time per log, and none while sharing ends.
  perform from public.logs l where l.id = $1 for no key update;
  if not public.is_member($1) then
    raise exception 'Membership required' using errcode = '42501';
  end if;

  select b.* into saved from public.birth_details b where b.log_id = $1;
  if not found then
    saved.log_id := $1;
    saved.revision := 0;
  end if;
  if $3 is not null and $3 <> saved.revision then
    return saved;
  end if;
  before := saved;

  change := nullif($2 -> 'birth_date', 'null');
  if change is not null then
    if change ->> 'id' is null or change ->> 'wall' is null or change ->> 'counter' is null
       or change ->> 'value' !~ '^\d{4}-\d{2}-\d{2}$'
       or (change ->> 'value')::date > (now() at time zone 'utc')::date + 1 then
      raise exception 'Invalid birth date' using errcode = '22023';
    end if;
    stamp := least((change ->> 'wall')::bigint, latest);
    if membership_private.takes_birth_detail(
         saved.birth_date_id, saved.birth_date is null, saved.birth_date_seen, saved.birth_date_wall,
         saved.birth_date_counter, (change ->> 'id')::uuid, change ->> 'value' is null,
         (change ->> 'seen')::uuid, stamp, (change ->> 'counter')::bigint) then
      saved.birth_date := (change ->> 'value')::date;
      saved.birth_date_id := (change ->> 'id')::uuid;
      saved.birth_date_wall := stamp;
      saved.birth_date_counter := (change ->> 'counter')::bigint;
      saved.birth_date_seen := (change ->> 'seen')::uuid;
    end if;
  end if;

  change := nullif($2 -> 'sex', 'null');
  if change is not null then
    if change ->> 'id' is null or change ->> 'wall' is null or change ->> 'counter' is null
       or change ->> 'value' not in ('female', 'male') then
      raise exception 'Invalid sex' using errcode = '22023';
    end if;
    stamp := least((change ->> 'wall')::bigint, latest);
    if membership_private.takes_birth_detail(
         saved.sex_id, saved.sex is null, saved.sex_seen, saved.sex_wall, saved.sex_counter,
         (change ->> 'id')::uuid, change ->> 'value' is null, (change ->> 'seen')::uuid, stamp,
         (change ->> 'counter')::bigint) then
      saved.sex := change ->> 'value';
      saved.sex_id := (change ->> 'id')::uuid;
      saved.sex_wall := stamp;
      saved.sex_counter := (change ->> 'counter')::bigint;
      saved.sex_seen := (change ->> 'seen')::uuid;
    end if;
  end if;

  if saved is not distinct from before then
    return saved;
  end if;
  saved.revision := saved.revision + 1;
  if saved.revision = 1 then
    insert into public.birth_details select saved.*;
  else
    update public.birth_details b set
      revision = saved.revision,
      birth_date = saved.birth_date, birth_date_id = saved.birth_date_id,
      birth_date_wall = saved.birth_date_wall, birth_date_counter = saved.birth_date_counter,
      birth_date_seen = saved.birth_date_seen,
      sex = saved.sex, sex_id = saved.sex_id, sex_wall = saved.sex_wall,
      sex_counter = saved.sex_counter, sex_seen = saved.sex_seen
    where b.log_id = $1;
  end if;
  return saved;
end;
$$;
revoke all on function public.put_birth_details(uuid, jsonb, bigint) from public, anon, authenticated;
grant execute on function public.put_birth_details(uuid, jsonb, bigint) to authenticated;

alter publication supabase_realtime add table public.birth_details;
