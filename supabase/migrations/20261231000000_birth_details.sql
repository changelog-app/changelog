-- One birth date and one sex per shared log. They are not entries: older apps never see them, and
-- the row says nothing about who set them. Deleted with the log.
create table public.birth_details (
  log_id uuid primary key references public.logs(id) on delete cascade,
  revision bigint not null check (revision >= 0),
  -- Each field holds its last change. No ID: never set. An ID without a value: removed.
  birth_date date,
  birth_date_id uuid,
  birth_date_wall bigint,
  birth_date_counter bigint,
  sex text check (sex in ('female', 'male')),
  sex_id uuid,
  sex_wall bigint,
  sex_counter bigint,
  -- Every change decided about, taken or not, and all that its phone had replaced with it. A request may
  -- arrive twice, late or both: none of these counts again.
  decided uuid[] not null default '{}',
  check (num_nonnulls(birth_date_id, birth_date_wall, birth_date_counter) in (0, 3)),
  check (num_nonnulls(sex_id, sex_wall, sex_counter) in (0, 3)),
  check (birth_date_id is not null or birth_date is null),
  check (sex_id is not null or sex is null)
);

alter table public.birth_details enable row level security;
revoke all on public.birth_details from public, anon, authenticated;
create policy member_read on public.birth_details for select to authenticated using (public.is_member(log_id));
grant select on public.birth_details to authenticated;

-- A change replaces whatever its phone had seen. Otherwise neither knew of the other: a removal wins over a
-- value, and the later of two values wins.
create function membership_private.takes_birth_detail(
  current_id uuid, current_removed boolean, current_wall bigint, current_counter bigint,
  id uuid, removed boolean, seen uuid[], wall bigint, counter bigint
) returns boolean language sql immutable set search_path = '' as $$
  select case
    when $1 is null or $1 = any($7) then true
    when $2 then false
    when $6 then true
    else ($8, $9, $5) > ($3, $4, $1)
  end;
$$;
revoke all on function membership_private.takes_birth_detail(
  uuid, boolean, bigint, bigint, uuid, boolean, uuid[], bigint, bigint) from public, anon, authenticated;

-- changes: {"birth_date": {"id", "value", "wall", "counter", "seen", "agreed"}, "sex": {...}}, each field optional.
-- seen: the changes its phone had shown before and this one replaces there.
-- agreed: only for a value included while joining, the revision a caregiver saw then, 0 for no row. Another
-- revision by now: the log keeps what it has.
-- Same rules without a server: BirthDetailsServer in Core.
create function public.put_birth_details(log_id uuid, changes jsonb)
returns public.birth_details
language plpgsql security definer set search_path = '' as $$
declare
  saved public.birth_details;
  before public.birth_details;
  change jsonb;
  change_id uuid;
  seen uuid[];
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
    saved.decided := '{}';
  end if;
  before := saved;

  change := nullif($2 -> 'birth_date', 'null');
  if change is not null then
    if change ->> 'id' is null or change ->> 'wall' is null or change ->> 'counter' is null
       or change ->> 'value' !~ '^\d{4}-\d{2}-\d{2}$'
       or (change ->> 'value')::date > (now() at time zone 'utc')::date + 1 then
      raise exception 'Invalid birth date' using errcode = '22023';
    end if;
    change_id := (change ->> 'id')::uuid;
    seen := array(select x.id from jsonb_array_elements_text(change -> 'seen') as x(id) where x.id is not null)::uuid[];
    stamp := least((change ->> 'wall')::bigint, latest);
    if change_id <> all(saved.decided) then
      saved.decided := saved.decided || seen || change_id;
      if coalesce((change ->> 'agreed')::bigint = before.revision, true)
         and membership_private.takes_birth_detail(
           saved.birth_date_id, saved.birth_date is null, saved.birth_date_wall, saved.birth_date_counter,
           change_id, change ->> 'value' is null, seen, stamp, (change ->> 'counter')::bigint) then
        saved.birth_date := (change ->> 'value')::date;
        saved.birth_date_id := change_id;
        saved.birth_date_wall := stamp;
        saved.birth_date_counter := (change ->> 'counter')::bigint;
        saved.revision := before.revision + 1;
      end if;
    end if;
  end if;

  change := nullif($2 -> 'sex', 'null');
  if change is not null then
    if change ->> 'id' is null or change ->> 'wall' is null or change ->> 'counter' is null
       or change ->> 'value' not in ('female', 'male') then
      raise exception 'Invalid sex' using errcode = '22023';
    end if;
    change_id := (change ->> 'id')::uuid;
    seen := array(select x.id from jsonb_array_elements_text(change -> 'seen') as x(id) where x.id is not null)::uuid[];
    stamp := least((change ->> 'wall')::bigint, latest);
    if change_id <> all(saved.decided) then
      saved.decided := saved.decided || seen || change_id;
      if coalesce((change ->> 'agreed')::bigint = before.revision, true)
         and membership_private.takes_birth_detail(
           saved.sex_id, saved.sex is null, saved.sex_wall, saved.sex_counter,
           change_id, change ->> 'value' is null, seen, stamp, (change ->> 'counter')::bigint) then
        saved.sex := change ->> 'value';
        saved.sex_id := change_id;
        saved.sex_wall := stamp;
        saved.sex_counter := (change ->> 'counter')::bigint;
        saved.revision := before.revision + 1;
      end if;
    end if;
  end if;

  if saved is not distinct from before then
    return saved;
  end if;
  insert into public.birth_details as b select saved.*
  on conflict on constraint birth_details_pkey do update set
    revision = excluded.revision,
    birth_date = excluded.birth_date, birth_date_id = excluded.birth_date_id,
    birth_date_wall = excluded.birth_date_wall, birth_date_counter = excluded.birth_date_counter,
    sex = excluded.sex, sex_id = excluded.sex_id, sex_wall = excluded.sex_wall,
    sex_counter = excluded.sex_counter, decided = excluded.decided;
  return saved;
end;
$$;
revoke all on function public.put_birth_details(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.put_birth_details(uuid, jsonb) to authenticated;

alter publication supabase_realtime add table public.birth_details;
