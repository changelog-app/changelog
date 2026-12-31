"""New migrations keep existing data, on local Supabase.

Made-up rows in every table, then one new migration after the other, each with every scheduled job, then a comparison.
What counts as a change:
- a row, column or value that is lost or different, a row that is added
- a constraint, index, trigger, policy, view, sequence or function that is lost
- insert, update, delete or truncate on a table that existed before, even if it met no row here
- the same from a scheduled job, if the job or a function it goes through is new or different
- such a table replaced or its triggers switched: triggers note the statements
A new column is no change. intended_changes.txt lists what is meant, for each migration on its own.

instant_join.py runs this in CI. Alone, on a fresh local database:
supabase status -o json | python3 supabase/tests/kept_data.py supabase
"""

import json
import os
from pathlib import Path
import subprocess
import sys

from instant_join import PSQL, connect

HERE = Path(__file__).parent
MARKERS = ("rows", "keys", "ran", "objects")
MIGRATIONS = "supabase/migrations/"
# Every schema but Supabase's own. Same list as access.test.sql.
APP = """n.nspname !~ '^pg_' and n.nspname not in ('information_schema', '_analytics', '_realtime', '_supavisor',
    'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks',
    'pgtle', 'realtime', 'storage', 'supabase_functions', 'supabase_migrations', 'vault', 'kept_data')"""
# Plus the accounts.
TABLES = f"""from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind in ('r', 'p') and ({APP}
    or c.oid in ('auth.users'::regclass, 'auth.identities'::regclass)) order by 1 \\gexec"""
ROWS = f"""\\echo rows
select format('select %L, coalesce(jsonb_agg(to_jsonb(t)), ''[]'') from %1$s t', format('%I.%I', nspname, relname))
  {TABLES}
\\echo objects
with own as (select c.oid, format('%I.%I', n.nspname, c.relname) as name, c.relkind
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where {APP})
select name, 'constraint ' || conname from pg_constraint join own on own.oid = conrelid
union all select name, 'index ' || indexrelid::regclass from pg_index join own on own.oid = indrelid
union all select name, 'trigger ' || tgname from pg_trigger join own on own.oid = tgrelid
  where not tgisinternal and tgname <> 'kept_data'
union all select name, 'policy ' || polname from pg_policy join own on own.oid = polrelid
union all select name, case relkind when 'S' then 'sequence' else 'view' end from own where relkind in ('S', 'v', 'm')
union all select '', 'function ' || p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where {APP};\n"""
KEYS = """\\echo keys
select distinct on (i.indrelid) format('%I.%I', n.nspname, c.relname), (select jsonb_agg(attname) from pg_attribute a
    where a.attrelid = i.indrelid and a.attnum = any(i.indkey))
  from pg_index i join pg_class c on c.oid = i.indrelid join pg_namespace n on n.oid = c.relnamespace
  where i.indisunique and i.indpred is null and i.indexprs is null order by i.indrelid, i.indisprimary desc;\n"""
JOBS = """select format('set kept_data.job = %L', command), command from cron.job order by jobid \\gexec
reset kept_data.job;\n"""
# The stack's own scheduler stays off: it could run a job in between.
WATCH = f"""drop schema if exists kept_data cascade;
create schema kept_data;
create table kept_data.ran(change text, source text, known boolean not null default false);
create function kept_data.note() returns trigger language plpgsql security definer set search_path = '' as $$
declare
  job text := nullif(current_setting('kept_data.job', true), '');
  stack text;
  source text;
begin
  if job is not null then
    -- What the statement comes from: the job's command and the text of every function on the way here.
    get diagnostics stack = pg_context;
    select concat(job, string_agg(p.prosrc, '' order by p.oid)) into source from pg_catalog.pg_proc p
      where p.pronamespace <> 'pg_catalog'::pg_catalog.regnamespace and position(p.proname::text in stack) > 0;
  end if;
  insert into kept_data.ran(change, source) values (format('%s%I.%I %s ran',
    case when job is not null then 'scheduled job: ' end, tg_table_schema, tg_table_name, lower(tg_op)), source);
  return null;
end $$;
select format('create trigger kept_data after insert or update or delete or truncate on %I.%I
  for each statement execute function kept_data.note()', nspname, relname) {TABLES}
-- Also while a session replays data. Only the owner of a table can say so, for the accounts Supabase is.
select format('alter table %s enable always trigger kept_data', tgrelid::regclass) from pg_trigger t
  join pg_class c on c.oid = t.tgrelid where tgname = 'kept_data' and pg_get_userbyid(relowner) = current_user \\gexec
-- Switching a trigger writes its row anew, on another place.
create table kept_data.watched as select tgrelid, tgrelid::regclass::text as name, ctid as place from pg_trigger
  where tgname = 'kept_data';
select cron.alter_job(jobid, active := false) from cron.job;
{JOBS}update kept_data.ran set known = true;\n"""
AFTER = f"""{JOBS}\\echo ran
select distinct change from kept_data.ran r where not known and not exists (
  select from kept_data.ran k where k.known and (k.change, k.source) = (r.change, r.source))
union all select format('%s triggers changed', case when w.name like '%.%' then w.name else 'public.' || w.name end)
  from kept_data.watched w where to_regclass(w.name) is not null and not exists (
    select from pg_trigger t where t.tgrelid = to_regclass(w.name) and t.tgname = 'kept_data' and t.ctid = w.place);
{ROWS}"""

# What this check has to notice. Each runs on the made-up rows, plus a table in a schema of its own, and is taken back.
OWN_SCHEMA = """create schema _kept_data_sample;
create table _kept_data_sample.t(id int primary key);
insert into _kept_data_sample.t values (1);\n"""
SAMPLES = {
    "alter table public.events add column kept_data_sample text": [],
    "create index kept_data_sample on public.events(type)": [],
    "update public.events set line = '{}'": ["public.events update ran", "public.events.line changed"],
    "update public.members set display_name = 'x' where false": ["public.members update ran"],
    "merge into public.invites i using public.logs l on l.id = i.log_id when matched then delete":
        ["public.invites delete ran", "public.invites rows lost"],
    "do $$ begin execute 'dr' || 'op table public.birth_details cascade'; end $$":
        ["function put_birth_details(uuid,jsonb) lost", "public.birth_details lost"],
    "drop trigger read_event_line on public.events": ["public.events trigger read_event_line lost"],
    "alter table public.members drop constraint members_status_check":
        ["public.members constraint members_status_check lost"],
    "alter table public.members rename column display_name to kept_data_sample": ["public.members.display_name lost"],
    "alter table public.events alter column type type text using 'x'": ["public.events.type changed"],
    "alter table public.events rename column id to kept_data_sample;"
    "alter table public.events alter column type type text using 'x'":
        ["public.events.id lost", "public.events.type changed"],
    "alter table public.activity_tokens disable trigger user; delete from public.activity_tokens":
        ["public.activity_tokens rows lost", "public.activity_tokens triggers changed"],
    "alter table public.events disable trigger user; delete from public.events where at_ms < 0;"
    "alter table public.events enable trigger user": ["public.events triggers changed"],
    "set session_replication_role = replica; delete from public.events where at_ms < 0; reset session_replication_role":
        ["public.events delete ran"],
    "create table public.kept_data_sample as select * from public.summary where hlc_w > 0; drop table public.summary;"
    "alter table public.kept_data_sample rename to summary": [
        "public.summary constraint summary_log_id_fkey lost", "public.summary constraint summary_pkey lost",
        "public.summary index summary_pkey lost", "public.summary policy member_read lost",
        "public.summary trigger mark_widgets lost", "public.summary trigger mark_widgets_first lost",
        "public.summary triggers changed"],
    "insert into public.logs(id, owner_id) select id, owner_id from public.logs on conflict do nothing":
        ["public.logs insert ran"],
    "select cron.schedule('kept_data_sample', '0 0 * * *', 'delete from public.invites where consumed_by is null')":
        ["public.invites rows lost", "scheduled job: public.invites delete ran"],
    "select cron.schedule('kept_data_sample', '0 0 * * *', 'delete from public.events where at_ms < 0')":
        ["scheduled job: public.events delete ran"],
    "create or replace function push_private.sweep() returns void language sql"
    " as 'delete from public.summary where false'":
        ["scheduled job: public.summary delete ran"],
    # Same table, same kind of statement as the job had before.
    "create or replace function push_private.expire(p_job uuid default null) returns void language sql"
    " as 'update public.push_jobs set state = state where false'": ["scheduled job: public.push_jobs update ran"],
    "select cron.schedule('push-sweep', '* * * * *', 'update public.push_jobs set state = state where false')":
        ["scheduled job: public.push_jobs update ran"],
    "delete from _kept_data_sample.t where id > 1": ["_kept_data_sample.t delete ran"],
}


def psql(script):
    done = subprocess.run(PSQL + ["-f", "-"], input=script, text=True, capture_output=True, timeout=60, cwd=HERE)
    if done.returncode:
        sys.exit(f"Local database: {done.stderr.strip()}")
    return done.stdout


def section(output, name):
    """Lines after the last `name` marker, up to the next marker."""
    lines = output.splitlines()
    start = len(lines) - lines[::-1].index(name)
    stop = next((i for i in range(start, len(lines)) if lines[i] in MARKERS), len(lines))
    return lines[start:stop]


def tables(output, name="rows"):
    found = (line.partition("|") for line in section(output, name))
    return {table: json.loads(value) for table, _, value in found if value.startswith("[")}


def objects(output):
    return {tuple(line.split("|", 1)) for line in section(output, "objects")}


def lost_objects(before, after, gone):
    """Without those of a table that is lost itself."""
    return {f"{table} {name} lost".strip() for table, name in before - after if table not in gone}


def differences(before, keys, after):
    for table, old in before.items():
        if table not in after:
            yield f"{table} lost"
            continue
        columns = sorted(old[0]) if old else []
        new = after[table]
        lost = [column for column in columns if new and column not in new[0]]
        yield from (f"{table}.{column} lost" for column in lost)
        kept = [column for column in columns if column not in lost]
        key = keys.get(table, columns)
        if set(key) & set(lost):
            # No way to pair the rows any more. Compare what each remaining column holds.
            held = lambda rows, column: sorted(json.dumps(row[column]) for row in rows)
            yield from (f"{table}.{column} changed" for column in kept if held(old, column) != held(new, column))
            continue
        old, new = ({json.dumps([row[column] for column in key]): row for row in rows} for rows in (old, new))
        if old.keys() - new.keys():
            yield f"{table} rows lost"
        if new.keys() - old.keys():
            yield f"{table} rows added"
        both = old.keys() & new.keys()
        yield from (f"{table}.{column} changed" for column in kept
                    if any(old[row][column] != new[row][column] for row in both))


def changes(start, end):
    gone = tables(start).keys() - tables(end).keys()
    return sorted({*section(end, "ran"), *differences(tables(start), tables(start, "keys"), tables(end)),
                   *lost_objects(objects(start), objects(end), gone)})


def base():
    """What the change is compared to: from the event in Actions, else where this branch left main."""
    if "GITHUB_EVENT_PATH" not in os.environ:
        return subprocess.check_output(["git", "merge-base", "origin/main", "HEAD"], text=True, timeout=15).strip()
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    found = (event.get("pull_request", {}).get("base", {}).get("sha") or event.get("merge_group", {}).get("base_sha")
             or event.get("before") or "")
    return found if found.strip("0") else None


def names(revision):
    listed = subprocess.check_output(["git", "ls-tree", "--name-only", revision, MIGRATIONS], text=True, timeout=15)
    return {Path(path).name for path in listed.splitlines()}


def need_rows(start):
    empty = [table for table, found in tables(start).items() if not found]
    if empty:
        sys.exit(f"synthetic_rows.psql has no row for {', '.join(empty)}. It runs before and after the new migrations.")


def check_samples(rows):
    start = psql(f"begin;\n{rows}{KEYS}{ROWS}rollback;")
    need_rows(start)
    count = len(tables(start))
    for sample, expected in SAMPLES.items():
        found = psql(f"begin;\n{rows}{OWN_SCHEMA}{WATCH}{KEYS}{ROWS}\\echo change\n{sample};\n{AFTER}rollback;")
        start, _, end = found.partition("\nchange\n")
        if changes(start, end) != expected:
            sys.exit(f"Sample: {sample}\nexpected {expected}\nfound    {changes(start, end)}")
    print(f"{count} tables with rows, {len(SAMPLES)} samples behave as expected.")


def check_migrations(rows, since, cli):
    """False if there was nothing to check."""
    old, new = names(since), names("HEAD") - names(since)
    if not new:
        print("No new migration.")
        return False
    if min(new) < max(old):
        sys.exit(f"{min(new)} sorts before {max(old)}, which is on main already. Give it a later time.")
    subprocess.run([*cli, "db", "reset", "--no-seed", "--version", max(old).split("_")[0]], check=True)
    psql(rows)
    lines = [line.split(maxsplit=1) for line in (HERE / "intended_changes.txt").read_text().splitlines() if line]
    failed = False
    for name in sorted(new):
        start = psql(f"{WATCH}{KEYS}{ROWS}")
        if name == min(new):
            need_rows(start)
        # The CLI ran them all for instant_join.py. Here one at a time, so that each has its own changes.
        psql(Path(MIGRATIONS, name).read_text())
        found, meant = set(changes(start, psql(AFTER))), {line[1] for line in lines if line[0] == name}
        for change in sorted(found - meant):
            print(f"Not listed in intended_changes.txt: {name} {change}")
        for change in sorted(meant - found):
            print(f"Listed in intended_changes.txt but didn't happen: {name} {change}")
        if found == meant:
            print(f"{name}: existing data kept" + (f", except {', '.join(sorted(meant))}." if meant else "."))
        failed |= found != meant
    if failed:
        sys.exit(1)
    return True


def run(cli):
    sys.stdout.reconfigure(line_buffering=True)
    rows, since = (HERE / "synthetic_rows.psql").read_text(), base()
    check_samples(rows)
    if since and check_migrations(rows, since, cli):
        # The next test starts without these rows.
        subprocess.run([*cli, "db", "reset", "--no-seed"], check=True)


if __name__ == "__main__":
    connect()
    run(sys.argv[1:])
