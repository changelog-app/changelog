create function public.log_roster(log_id uuid, practice boolean)
returns table(user_id uuid, display_name text, role text, join_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  caller_is_owner boolean;
begin
  select m.role = 'owner' into caller_is_owner
    from public.members m join public.logs l on l.id = m.log_id
    where m.log_id = $1 and m.user_id = caller and m.status = 'active'
      and l.practice = $2 and l.ended_at is null;
  if not found then
    raise exception 'Active membership required' using errcode = '42501';
  end if;

  return query
    select m.user_id, m.display_name,
           case when m.role = 'owner' then 'owner' else 'partner' end,
           case when caller_is_owner or m.user_id = caller then m.caregiver_id end
      from public.members m
      where m.log_id = $1 and m.status = 'active'
      order by (m.role = 'owner') desc, m.display_name, m.user_id;
end;
$$;
revoke all on function public.log_roster(uuid, boolean) from public, anon, authenticated;
grant execute on function public.log_roster(uuid, boolean) to authenticated;
