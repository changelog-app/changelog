-- What one account can store has a limit far above a family's use. Only number and size count, never content.
-- Nothing stored is touched: whoever is over a limit keeps everything.

-- 1. What an account wrote and is still stored: up to 200,000 rows and 150 MB. Deleting a log or an account
--    frees its share.
create table membership_private.stored (
  user_id uuid primary key references auth.users on delete cascade,
  rows bigint not null,
  bytes bigint not null
);
alter table membership_private.stored enable row level security;
revoke all on membership_private.stored from public, anon, authenticated;

-- Arguments: the column with the author, the column whose size counts. Another table joins with two triggers like these.
-- 54000 is new to the app: the entry stays on the phone, waiting, sync shows its warning and slows down.
-- Never 23514 here. To the app that means "the log will never take this entry".
create function membership_private.count_stored() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  author record;
  total membership_private.stored;
begin
  -- In one order, so two of these never block each other.
  for author in execute format('select %I as id, count(*) as rows, coalesce(sum(octet_length(%I)), 0) as bytes
      from changed group by 1 order by 1', tg_argv[0], tg_argv[1]) loop
    if tg_op = 'DELETE' then
      update membership_private.stored s
        set rows = greatest(s.rows - author.rows, 0), bytes = greatest(s.bytes - author.bytes, 0)
        where s.user_id = author.id;
    else
      insert into membership_private.stored as s values (author.id, author.rows, author.bytes)
        on conflict (user_id) do update set rows = s.rows + excluded.rows, bytes = s.bytes + excluded.bytes
        returning * into total;
      if total.rows > 200000 or total.bytes > 150000000 then
        raise exception 'This account has reached its limit' using errcode = '54000';
      end if;
    end if;
  end loop;
  return null;
end;
$$;
create trigger count_stored after insert on public.events referencing new table as changed
  for each statement execute function membership_private.count_stored('created_by', 'line');
create trigger uncount_stored after delete on public.events referencing old table as changed
  for each statement execute function membership_private.count_stored('created_by', 'line');

insert into membership_private.stored(user_id, rows, bytes)
  select e.created_by, count(*), sum(octet_length(e.line)) from public.events e
    where exists (select from auth.users u where u.id = e.created_by) group by e.created_by;

-- 2. Rows beside the entries. Phones and unused codes make room for a new one, the rest is refused.
create function membership_private.limit_rows() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  full_now boolean := false;
begin
  case tg_table_name
    when 'devices' then
      -- A reinstalled app leaves its old row behind. A phone that lost its row registers again when opened, but
      -- sends its widget token only after iOS changed it. So phones without any token go first.
      delete from public.devices d where d.id in (select o.id from public.devices o
        where o.user_id = new.user_id and o.id <> new.id
        order by num_nonnulls(o.apns_token, o.widget_token) > 0 desc, o.updated_at desc, o.id offset 39);
    when 'invites' then
      delete from public.invites i where i.id in (select o.id from public.invites o
        where o.log_id = new.log_id and o.consumed_by is null and o.id <> new.id
        order by o.expires_at desc, o.id offset 19);
    when 'logs' then
      full_now := (select count(*) from public.logs l where l.owner_id = new.owner_id) > 50;
    when 'activity_tokens' then
      full_now := (select count(*) from public.activity_tokens t where t.device_id = new.device_id) > 50;
    when 'device_recovery' then
      full_now := (select count(*) from membership_private.device_recovery r
        where r.log_id = new.log_id and r.user_id = new.user_id) > 200;
  end case;
  if full_now then
    raise exception 'This account has reached its limit' using errcode = '54000';
  end if;
  return null;
end;
$$;
create trigger limit_rows after insert on public.devices
  for each row execute function membership_private.limit_rows();
create trigger limit_rows after insert on public.invites
  for each row execute function membership_private.limit_rows();
create trigger limit_rows after insert on public.logs
  for each row execute function membership_private.limit_rows();
create trigger limit_rows after insert on public.activity_tokens
  for each row execute function membership_private.limit_rows();
create trigger limit_rows after insert on membership_private.device_recovery
  for each row execute function membership_private.limit_rows();

-- 3. Size of the rest, checked only when that value is written: other updates of a stored row always work.
create function membership_private.limit_size() returns trigger
language plpgsql set search_path = '' as $$
declare
  too_big boolean;
begin
  if tg_table_name = 'devices' then
    too_big := greatest(length(new.apns_token), length(new.pts_token), length(new.widget_token)) > 2048;
  elsif tg_table_name = 'activity_tokens' then
    too_big := length(new.token) > 2048;
  else
    too_big := cardinality(new.decided) > 2000;
  end if;
  if too_big then
    raise exception 'Too long' using errcode = '54000';
  end if;
  return new;
end;
$$;
create trigger limit_size before insert or update of apns_token, pts_token, widget_token on public.devices
  for each row execute function membership_private.limit_size();
create trigger limit_size before insert or update of token on public.activity_tokens
  for each row execute function membership_private.limit_size();
create trigger limit_size before insert or update of decided on public.birth_details
  for each row execute function membership_private.limit_size();

-- 4. Live updates announce new and changed rows. A deleted log shows at the app's next membership check.
alter publication supabase_realtime set (publish = 'insert, update');

-- 5. Removing someone ends the log's unused codes.
create function membership_private.end_codes() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() <> old.user_id then
    update public.invites i set expires_at = now()
      where i.log_id = old.log_id and i.consumed_by is null and i.expires_at > now();
  end if;
  return null;
end;
$$;
create trigger end_codes after delete on public.members
  for each row when (old.role = 'member') execute function membership_private.end_codes();

revoke all on function membership_private.count_stored(), membership_private.limit_rows(), membership_private.limit_size(),
  membership_private.end_codes() from public, anon, authenticated;

-- 6. The scheduler keeps a row per run, one a minute. A week is enough.
select cron.schedule('clean-job-history', '17 3 * * *',
  $$delete from cron.job_run_details where coalesce(end_time, start_time) < now() - interval '7 days'$$);
