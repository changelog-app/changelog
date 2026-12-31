"""New migrations keep existing data, on local Supabase.

Made-up rows in every table, then one new migration after the other, then a comparison.
What counts as a change:
- a row, column or value that is lost or different, a row that is added
- a column, constraint, index, trigger, policy, view, type or scheduled job that is lost or defined differently, a
  sequence that is lost or set, a lost function, schema or extension
- insert, update, delete or truncate on a table that existed before, even if it met no row here
- such a table replaced or its triggers switched: triggers note the statements
- in the migration's text: a write to one of Supabase's own schemas (sign-ins, secrets, files)
- in code: every write that a `do` block, a function the migration calls, or a new or changed scheduled job contains,
  since its condition may not be met here
A new column is no change. intended_changes.txt lists what is meant, for each migration on its own.

instant_join.py runs this in CI. Alone, on a fresh local database:
supabase status -o json | python3 supabase/tests/kept_data.py supabase
"""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

from instant_join import PSQL, connect

HERE = Path(__file__).parent
MARKERS = ("rows", "keys", "ran", "objects", "code")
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
select jsonb_build_array(name, object, definition) from (
  select name, '.' || attname as object, concat_ws(' ', format_type(atttypid, atttypmod),
      case when attnotnull then 'not null' end, attidentity, attgenerated, pg_get_expr(adbin, adrelid)) as definition
    from own join pg_attribute on attrelid = own.oid and attnum > 0 and not attisdropped and relkind in ('r', 'p')
    left join pg_attrdef on (adrelid, adnum) = (attrelid, attnum)
  union all select name, ' constraint ' || conname, pg_get_constraintdef(c.oid)
    from pg_constraint c join own on own.oid = conrelid
  union all select name, ' index ' || indexrelid::regclass, pg_get_indexdef(indexrelid)
    from pg_index join own on own.oid = indrelid
  union all select name, ' trigger ' || tgname, concat_ws(' ', tgenabled, pg_get_triggerdef(t.oid))
    from pg_trigger t join own on own.oid = tgrelid where not tgisinternal and tgname <> 'kept_data'
  union all select name, ' policy ' || polname, concat_ws(' ', polcmd, polpermissive, polroles::regrole[],
      pg_get_expr(polqual, polrelid), 'check', pg_get_expr(polwithcheck, polrelid))
    from pg_policy join own on own.oid = polrelid
  union all select name, ' view', pg_get_viewdef(own.oid) from own where relkind in ('v', 'm')
  union all select format('%I.%I', schemaname, sequencename), ' sequence', to_jsonb(s)::text
    from pg_sequences s join pg_namespace n on n.nspname = schemaname where {APP}
  union all select '', 'type ' || t.oid::regtype, concat_ws(' ', format_type(typbasetype, typtypmod), typnotnull,
      typdefault,
      (select string_agg(enumlabel, ', ' order by enumsortorder) from pg_enum where enumtypid = t.oid),
      (select string_agg(pg_get_constraintdef(oid), ', ' order by conname) from pg_constraint where contypid = t.oid))
    from pg_type t join pg_namespace n on n.oid = t.typnamespace where typtype in ('e', 'd', 'r') and {APP}
  union all select '', 'job ' || coalesce(jobname, jobid::text), concat_ws(' ', active, schedule, command) from cron.job
  union all select '', 'schema ' || nspname, null from pg_namespace where nspname !~ '^pg_' and nspname <> 'kept_data'
  union all select '', 'extension ' || extname, null from pg_extension
  union all select '', 'function ' || p.oid::regprocedure, null
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where {APP}) o;
\\echo code
select jsonb_build_array(null, command) from cron.job
union all select jsonb_build_array(proname, pg_get_functiondef(p.oid))
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace where prokind in ('f', 'p') and {APP};\n"""
KEYS = """\\echo keys
select distinct on (i.indrelid) format('%I.%I', n.nspname, c.relname), (select jsonb_agg(attname) from pg_attribute a
    where a.attrelid = i.indrelid and a.attnum = any(i.indkey))
  from pg_index i join pg_class c on c.oid = i.indrelid join pg_namespace n on n.oid = c.relnamespace
  where i.indisunique and i.indpred is null and i.indexprs is null and not exists (select from pg_attribute a
    where a.attrelid = i.indrelid and a.attnum = any(i.indkey) and not a.attnotnull)
  order by i.indrelid, i.indisprimary desc;\n"""
# February 30: the stack's own scheduler could run a job in between.
WATCH = f"""drop schema if exists kept_data cascade;
create schema kept_data;
create table kept_data.ran(change text);
create function kept_data.note() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into kept_data.ran values (format('%I.%I %s ran', tg_table_schema, tg_table_name, lower(tg_op)));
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
select cron.alter_job(jobid, schedule := '0 0 30 2 *') from cron.job;\n"""
AFTER = f"""\\echo ran
select distinct change from kept_data.ran
union all select format('%s triggers changed', case when w.name like '%.%' then w.name else 'public.' || w.name end)
  from kept_data.watched w where to_regclass(w.name) is not null and not exists (
    select from pg_trigger t where t.tgrelid = to_regclass(w.name) and t.tgname = 'kept_data' and t.ctid = w.place);
{ROWS}"""

# Read from the text, comments left out and white space made even. Nothing can watch the tables Supabase owns.
# cron stays out: jobs are compared above, the rest is history.
FLAGS = re.IGNORECASE | re.VERBOSE
COMMENT = re.compile(r"""('(?:[^']|'')*')|--[^\r\n]*|/\*.*?\*/""", re.DOTALL)
SUPABASE = r"""\b(auth|graphql|graphql_public|net|pgmq|pgsodium|realtime|storage|supabase_functions
    |supabase_migrations|vault|_analytics|_realtime|_supavisor)\b"""
SUPABASE_TABLE = rf"""(?<![\w.])"?{SUPABASE}"?\s?\.\s?"?(\w+)"""
TARGET = re.compile(rf"""\b(insert|update|delete|merge|alter)\s(?:(?:into|from|table|only|if|exists|foreign
    |materialized|view|sequence|function|procedure|type|index|(?:policy|trigger)\s(?:"[^"]*"|\S+)\son)\s)*
    {SUPABASE_TABLE}""", FLAGS)
WHOLE_STATEMENT = re.compile(r"""(?:^|[;'$]|\b(?:then|begin|loop|else))\s?(drop|truncate)\b([^;]*)""", FLAGS)
SEARCH_PATH = re.compile(rf"""\bsearch_path['"]?\s?(?:=|,|to\s)\s?(?:[\w"'$]+\s?,\s?)*["']?{SUPABASE}""", FLAGS)
DO_BLOCK = re.compile(r"""\bdo\s(?:language\s\w+\s)?(\$\w*\$)(.*?)\1""", FLAGS)
FUNCTION = re.compile(r"""\b(?:function|procedure)\s(?:"?\w+"?\s?\.\s?)?"?(\w+)"?\s?\([^;$]*(\$\w*\$)(.*?)\2""", FLAGS)
STATEMENT = re.compile(r"""(?:^|;)\s?((?:select|call|with|insert|update|delete|merge)\b[^;]*)""", FLAGS)
CALL = re.compile(r"""(\w+)"?\s?\(""", FLAGS)
WRITE = re.compile(r"""\b((?:insert\sinto|(?<!for\s)(?<!key\s)(?<!do\s)update|delete\sfrom|merge\sinto
    |truncate|drop|alter)(?:\s(?:table|only|if|exists))*\s(?!"?cron\b)[^\s;(']+)""", FLAGS)
# The CLI runs a file in one transaction, but for these.
NO_TRANSACTION = re.compile(r"\b(concurrently|vacuum)\b|transaction=false", re.IGNORECASE)

# What this check has to notice. Each runs on the made-up rows, plus a table in a schema of its own, and is taken back.
OWN = "_kept_data_sample.t"
OWN_TABLE = f"""create schema _kept_data_sample;
create table {OWN}(id int primary key, note text not null default 'x' check (note <> ''));
create unique index t_note on {OWN}(note);
create sequence _kept_data_sample.s;
create type _kept_data_sample.kind as enum ('a', 'b');
create table _kept_data_sample.history(id int primary key);
insert into _kept_data_sample.history values (1);
create function _kept_data_sample.old(id int) returns boolean language sql as 'select id > 9';
create function _kept_data_sample.clean() returns void language sql
  begin atomic delete from _kept_data_sample.history where _kept_data_sample.old(id); end;
select cron.schedule('kept_data_clean', '0 0 * * *', 'select _kept_data_sample.clean()');
insert into {OWN} values (1, 'x');\n"""
SAMPLES = {
    # Nothing that was there changes.
    f"alter table {OWN} add column later text": [],
    f"create index t_later on {OWN}(note)": [],
    # Values and statements
    "update public.events set line = '{}'": ["public.events update ran", "public.events.line changed"],
    "update public.members set display_name = 'x' where false": ["public.members update ran"],
    "merge into public.invites i using public.logs l on l.id = i.log_id when matched then delete":
        ["public.invites delete ran", "public.invites rows lost"],
    "insert into public.logs(id, owner_id) select id, owner_id from public.logs on conflict do nothing":
        ["public.logs insert ran"],
    f"delete from {OWN} where id > 1": [f"{OWN} delete ran"],
    "delete from auth.sessions where false": ["auth.sessions delete in the text"],
    "do $$ begin if (select count(*) from public.events) > 1000 then delete from public.events; end if; end $$":
        ["code: delete from public.events"],
    "create function pg_temp.fix() returns void language plpgsql as $$ begin"
    " if (select count(*) from public.events) > 1000 then delete from public.events; end if; end $$;"
    "select pg_temp.fix(); drop function pg_temp.fix()": ["code: delete from public.events"],
    # Triggers switched, skipped or left behind
    f"alter table {OWN} disable trigger user; delete from {OWN}": [f"{OWN} rows lost", f"{OWN} triggers changed"],
    "alter table public.events disable trigger user; delete from public.events where at_ms < 0;"
    "alter table public.events enable trigger user": ["public.events triggers changed"],
    "set session_replication_role = replica; delete from public.events where at_ms < 0; reset session_replication_role":
        ["public.events delete ran"],
    f"create table _kept_data_sample.copy as select * from {OWN} where id > 0; drop table {OWN};"
    "alter table _kept_data_sample.copy rename to t": [
        f"{OWN} constraint t_note_check lost", f"{OWN} constraint t_pkey lost",
        f"{OWN} index _kept_data_sample.t_note lost", f"{OWN} index _kept_data_sample.t_pkey lost",
        f"{OWN} triggers changed", f"{OWN}.id redefined", f"{OWN}.note redefined"],
    # Definitions
    f"do $$ begin execute 'dr' || 'op table {OWN}'; end $$": [f"{OWN} lost"],
    f"alter table {OWN} alter column note type text using 'y'": [f"{OWN}.note changed"],
    f"alter table {OWN} alter column note drop not null": [f"{OWN}.note redefined"],
    f"alter table {OWN} drop constraint t_note_check, add constraint t_note_check check (true)":
        [f"{OWN} constraint t_note_check redefined"],
    f"drop index _kept_data_sample.t_note; create index t_note on {OWN}(note)":
        [f"{OWN} index _kept_data_sample.t_note redefined"],
    f"alter table {OWN} rename column id to number; alter table {OWN} alter column note type text using 'y'": [
        f"{OWN} constraint t_pkey redefined", f"{OWN} index _kept_data_sample.t_pkey redefined",
        f"{OWN}.id lost", f"{OWN}.note changed"],
    f"truncate {OWN}; alter table {OWN} drop column note": [
        f"{OWN} constraint t_note_check lost", f"{OWN} index _kept_data_sample.t_note lost", f"{OWN} rows lost",
        f"{OWN} truncate ran", f"{OWN}.note lost"],
    "select setval('_kept_data_sample.s', 5)": ["_kept_data_sample.s sequence redefined"],
    "alter type _kept_data_sample.kind rename value 'a' to 'c'": ["type _kept_data_sample.kind redefined"],
    "drop trigger read_event_line on public.events": ["public.events trigger read_event_line lost"],
    "drop policy member_read on public.events; create policy member_read on public.events for select using (true)":
        ["public.events policy member_read redefined"],
    # Scheduled jobs
    "select cron.schedule('kept_data_sample', '0 0 * * *', 'delete from public.events where at_ms < 0')":
        ["code: delete from public.events"],
    "select cron.schedule('push-sweep', '* * * * *', 'update public.push_jobs set state = state where false')":
        ["code: update public.push_jobs", "job push-sweep redefined"],
    "create or replace function push_private.sweep() returns void language sql"
    " as 'delete from public.summary where false'": ["code: delete from public.summary"],
    # The job's own text stays, a function it goes through differs.
    "create or replace function _kept_data_sample.old(id int) returns boolean language sql as 'select true'":
        ["code: delete from _kept_data_sample.history"],
    "select cron.alter_job(jobid, active := false) from cron.job where jobname = 'push-sweep'":
        ["job push-sweep redefined"],
}


def psql(script, *options):
    done = subprocess.run([*PSQL, *options, "-f", "-"], input=script, text=True, capture_output=True, timeout=60,
                          cwd=HERE)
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
    return {(table, name): definition for table, name, definition in map(json.loads, section(output, "objects"))}


def row_changes(before, keys, after):
    for table, old in before.items():
        if table not in after:
            yield f"{table} lost"
            continue
        new = after[table]
        kept = sorted(set(old[0]) & set(new[0])) if old and new else []
        key = keys.get(table, kept)
        if old and new and not set(key) <= set(kept):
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


def object_changes(before, after, gone):
    """Without what belonged to a table that is lost itself."""
    for (table, name), definition in before.items():
        if (table, name) not in after:
            if table not in gone:
                yield f"{table}{name} lost"
        elif after[table, name] != definition:
            yield f"{table}{name} redefined"


def bare(text):
    return " ".join(COMMENT.sub(lambda found: found[1] or " ", text).split())


def code(output):
    """The scheduled jobs' commands, and the functions by name."""
    jobs, functions = [], {}
    for name, text in map(json.loads, section(output, "code")):
        if name is None:
            jobs.append(bare(text))
        else:
            functions.setdefault(name, set()).add(bare(text))
    return jobs, functions


def reached(text, functions):
    """The text, the functions it calls, those they call, and so on."""
    found, left = set(), {text}
    while left:
        found |= left
        left = {body for one in left for name in CALL.findall(one) for body in functions.get(name, ())} - found
    return frozenset(found)


def written(migration, before=([], {}), after=([], {})):
    text = bare(migration)
    targets = [*TARGET.findall(text), *((verb, *name) for verb, rest in WHOLE_STATEMENT.findall(text)
                                        for name in re.findall(SUPABASE_TABLE, rest, FLAGS))]
    yield from (f"{schema}.{table} {verb} in the text".lower() for verb, schema, table in targets)
    yield from (f"search_path {schema} in the text".lower() for schema in SEARCH_PATH.findall(text))

    jobs, functions = after
    known = {reached(job, before[1]) for job in before[0]}
    found = {one for job in jobs if reached(job, functions) not in known for one in reached(job, functions)}
    # Also those that are dropped again at the end.
    functions = {name: set(bodies) for name, bodies in functions.items()}
    for name, _, body in FUNCTION.findall(text):
        functions.setdefault(name, set()).add(body)
    rest = FUNCTION.sub(" ", text)
    for _, block in DO_BLOCK.findall(rest):
        found |= reached(block, functions)
    for statement in STATEMENT.findall(re.sub("'[^']*'", "''", DO_BLOCK.sub(";", rest))):
        found |= reached(statement, functions) - {statement}
    yield from (f"code: {write}".lower() for one in found for write in WRITE.findall(one))


def changes(start, migration, end):
    before, after = tables(start), tables(end)
    return sorted({*section(end, "ran"), *written(migration, code(start), code(end)),
                   *row_changes(before, tables(start, "keys"), after),
                   *object_changes(objects(start), objects(end), before.keys() - after.keys())})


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
        found = psql(f"begin;\n{rows}{OWN_TABLE}{WATCH}{KEYS}{ROWS}\\echo change\n{sample};\n{AFTER}rollback;")
        start, _, end = found.partition("\nchange\n")
        if changes(start, sample, end) != expected:
            sys.exit(f"Sample: {sample}\nexpected {expected}\nfound    {changes(start, sample, end)}")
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
    listed = (HERE / "intended_changes.txt").read_text().splitlines()
    lines = [line.split(maxsplit=1) for line in listed if line.strip()]
    failed = False
    for name in sorted(new):
        start = psql(f"{WATCH}{KEYS}{ROWS}")
        if name == min(new):
            need_rows(start)
        # The CLI ran them all for instant_join.py. Here one at a time, so that each has its own changes.
        # A table from an earlier one stays empty: it holds nobody's data yet.
        migration = Path(MIGRATIONS, name).read_text()
        psql(migration, *([] if NO_TRANSACTION.search(migration) else ["--single-transaction"]))
        found, meant = set(changes(start, migration, psql(AFTER))), {line[1] for line in lines if line[0] == name}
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
