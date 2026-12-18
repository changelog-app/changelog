create schema membership_private;
revoke all on schema membership_private from public, anon, authenticated;
create table membership_private.recovery (
  log_id uuid not null,
  user_id uuid not null,
  nonce_hash bytea not null,
  practice boolean not null,
  primary key (log_id, user_id),
  unique (user_id, practice, nonce_hash),
  foreign key (log_id, user_id) references public.members(log_id, user_id) on delete cascade
);
alter table membership_private.recovery enable row level security;
revoke all on membership_private.recovery from public, anon, authenticated;

-- The original argument name is wire-compatible. It supplies a private recovery nonce,
-- never a public attribution ID. A new membership gets a new server-generated caregiver_id.
create or replace function public.create_log(display_name text, caregiver_id uuid, practice boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  new_log uuid;
begin
  if not exists (select from auth.identities i where i.user_id = caller and i.provider = 'apple') then
    raise exception 'Sign in with Apple required' using errcode = '42501';
  end if;
  insert into public.logs(owner_id, practice) values (caller, $3) returning id into new_log;
  insert into public.members(log_id, user_id, caregiver_id, display_name, role, status)
    values (new_log, caller, gen_random_uuid(), btrim($1), 'owner', 'active');
  insert into membership_private.recovery(log_id, user_id, nonce_hash, practice)
    values (new_log, caller, sha256(uuid_send($2)), $3);
  return new_log;
end;
$$;

create function public.create_invite(log_id uuid, practice boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  code text;
  expiry timestamptz;
begin
  if auth.uid() is null or not exists (
    select from public.logs l where l.id = $1 and l.owner_id = auth.uid() and l.practice = $2
  ) then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  code := public.create_invite($1);
  select i.expires_at into strict expiry from public.invites i
    where i.code_hash = sha256(convert_to(code, 'UTF8'));
  return jsonb_build_object('code', code, 'expires_at', expiry);
end;
$$;

-- The original overloads remain in the schema, inaccessible to client roles.
revoke all on function public.create_invite(uuid), public.accept_invite(text,text,uuid)
  from public, anon, authenticated;
create function public.accept_invite(code text, display_name text, caregiver_id uuid, practice boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  joined uuid;
begin
  if not exists (select from auth.identities i where i.user_id = caller and i.provider = 'apple') then
    raise exception 'Sign in with Apple required' using errcode = '42501';
  end if;
  with consumed as (
    update public.invites i set consumed_by = caller
    from public.logs l
    where l.id = i.log_id and l.practice = $4
      and i.code_hash = sha256(convert_to($1, 'UTF8'))
      and i.expires_at > clock_timestamp() and i.consumed_by is null
      and not exists (select from public.members m where m.log_id = l.id and m.user_id = caller)
    returning i.log_id
  ), admitted as (
    insert into public.members(log_id, user_id, caregiver_id, display_name, role, status)
      select c.log_id, caller, gen_random_uuid(), btrim($2), 'member', 'pending' from consumed c
      returning log_id
  )
  insert into membership_private.recovery(log_id, user_id, nonce_hash, practice)
    select a.log_id, caller, sha256(uuid_send($3)), $4 from admitted a
    returning log_id into joined;
  if joined is null then
    raise exception 'Invalid invite' using errcode = '22023';
  end if;
  return joined;
end;
$$;

-- A pending caller may check their own status, but cannot select the log row.
create function public.membership_status(log_id uuid, practice boolean) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select case when m.role = 'owner' then 'owner' else m.status end
    from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = $1 and m.user_id = auth.uid() and l.practice = $2
  ), 'removed');
$$;

create function public.membership_for_caregiver(caregiver_id uuid, practice boolean)
returns table(log_id uuid, join_id uuid)
language sql stable security definer set search_path = '' as $$
  select m.log_id, m.caregiver_id from membership_private.recovery r
    join public.members m using (log_id, user_id) join public.logs l on l.id = m.log_id
    where r.user_id = auth.uid() and r.nonce_hash = sha256(uuid_send($1))
      and r.practice = $2 and l.practice = $2;
$$;

revoke all on function public.create_invite(uuid,boolean), public.accept_invite(text,text,uuid,boolean),
  public.membership_status(uuid,boolean), public.membership_for_caregiver(uuid,boolean)
  from public, anon, authenticated;
grant execute on function public.create_invite(uuid,boolean), public.accept_invite(text,text,uuid,boolean),
  public.membership_status(uuid,boolean), public.membership_for_caregiver(uuid,boolean) to authenticated;
