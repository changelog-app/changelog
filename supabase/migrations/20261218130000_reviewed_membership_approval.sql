create function public.approve_member(log_id uuid, user_id uuid, join_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.logs l where l.id = $1 and l.owner_id = auth.uid()
  ) then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  update public.members m set status = 'active'
    where m.log_id = $1 and m.user_id = $2 and m.caregiver_id = $3 and m.status = 'pending';
  if not found then
    raise exception 'Pending member required' using errcode = '22023';
  end if;
end;
$$;

-- Only the reviewed request may be approved, even after a leave and rejoin.
revoke all on function public.approve_member(uuid, uuid), public.approve_member(uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.approve_member(uuid, uuid, uuid) to authenticated;
