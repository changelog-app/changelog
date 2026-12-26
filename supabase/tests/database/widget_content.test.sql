begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- What a widget shows (#731). Synthetic entries only.
select gen_random_uuid() as owner, gen_random_uuid() as peer, gen_random_uuid() as outsider,
       gen_random_uuid() as log, gen_random_uuid() as other_log, gen_random_uuid() as cg, gen_random_uuid() as pcg,
       gen_random_uuid() as ocg, gen_random_uuid() as phone, gen_random_uuid() as partner, gen_random_uuid() as stranger \gset
insert into auth.users(id) values (:'owner'), (:'peer'), (:'outsider');
insert into logs(id,owner_id,practice) values (:'log',:'owner',false), (:'other_log',:'outsider',false);
insert into members(log_id,user_id,caregiver_id,display_name,role,status) values
  (:'log',:'owner',:'cg','A','owner','active'), (:'log',:'peer',:'pcg','B','member','active'),
  (:'other_log',:'outsider',:'ocg','C','owner','active');
insert into devices(id,log_id,user_id,widget_token,widget_key_hash) values
  (:'phone',:'log',:'owner','b1',sha256('phone')), (:'partner',:'log',:'peer','b2',sha256('partner')),
  (:'stranger',:'other_log',:'outsider','b3',sha256('stranger'));

create sequence pg_temp.clock;
grant usage on sequence pg_temp.clock to authenticated;
create function pg_temp.sign_in(p_user uuid, p_device uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub',p_user,'role','authenticated')::text, true);
  perform set_config('request.headers', jsonb_build_object('x-device-id',p_device)::text, true);
end;
$$;
create function pg_temp.line(p_id uuid, p_by uuid, p_type text default 'bottle') returns text language sql as $$
  select jsonb_build_object('v',2,'id',p_id,'by',p_by,'at',1,'hlc','[1,0]'::jsonb,'type',p_type)::text;
$$;
-- One bottle of 120 mL and one wet diaper, unless changed.
create function pg_temp.shown(p_change jsonb default '{}') returns jsonb language sql as $$
  select '{"since_ms":1000,"day_ms":500,"feeds":1,"bottle_ml":120.5,"wet":1,"dirty":0,
    "feed":{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5},"diaper":{"at_ms":3000,"kind":"wet"},
    "marks":[{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5},{"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet"}],
    "estimate":{"at_ms":9000,"from_min":120}}'::jsonb || p_change;
$$;
create function pg_temp.fields(p_content jsonb) returns jsonb language sql as $$
  select jsonb_build_object('last_feed_at_ms',2000,'last_diaper_at_ms',3000,'content',p_content);
$$;
create function pg_temp.add(p_log uuid, p_ids uuid[], p_by uuid, p_seen uuid, p_content jsonb, p_type text default 'bottle')
returns boolean language sql as $$
  select add_events(p_log, array(select pg_temp.line(i, p_by, p_type) from unnest(p_ids) i), p_seen,
    pg_temp.fields(p_content), nextval('pg_temp.clock'), 0);
$$;
create function pg_temp.reads(p_key text) returns jsonb language sql as $$
  select content from read_widget(sha256(p_key::bytea));
$$;
-- Widget marks since the last call.
create function pg_temp.woken() returns bigint language sql as $$
  with gone as (delete from push_private.marks where not bg returning 1) select count(*) from gone;
$$;

select ok(not has_function_privilege(r, f, 'execute'), r || ' cannot call ' || f)
from unnest(array['anon','authenticated']) r, unnest(array['read_widget(bytea)',
  'push_private.widget_content(jsonb)','push_private.widget_changed(jsonb,jsonb)',
  'push_private.entries_arrived(uuid,timestamptz)']) f;

-- The allowlist.
select is(push_private.widget_content(pg_temp.shown()), pg_temp.shown(), 'what a widget shows passes unchanged');
select is(push_private.widget_content(pg_temp.shown('{"note":"n","names":["x"],"milk":"formula","pump":{"ml":1},"growth":4}')
    || jsonb_build_object('feed', '{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5,"milk":"breast","note":"n","by":"x"}'::jsonb,
      'diaper', '{"at_ms":3000,"kind":"wet","note":"n"}'::jsonb,
      'marks', '[{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5,"diaper":"wet","milk":"breast","id":"x","note":"n"},
        {"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet","ml":5}]'::jsonb)),
  pg_temp.shown(), 'notes, names, milk type, growth, pumps and IDs are dropped at every level');
select is(push_private.widget_content(pg_temp.shown(m)), pg_temp.shown(m), 'builds through 2836 send marks without details: no zero is made up')
from (values ('{"marks":[{"at_ms":2000,"kind":"bottle","side":null},{"at_ms":3000,"kind":"diaper","side":null}]}'::jsonb)) t(m);
select is(push_private.widget_content(pg_temp.shown('{"marks":[{"at_ms":2000,"kind":"bottle","ml":0},{"at_ms":3000,"kind":"diaper","diaper":null,"ml":null}]}'))->'marks',
  '[{"at_ms":2000,"kind":"bottle","side":null,"ml":0},{"at_ms":3000,"kind":"diaper","side":null}]', 'a bottle without an amount says 0, unknown says nothing');
select is(push_private.widget_content(pg_temp.shown('{"feed":null,"diaper":null,"estimate":null,"marks":[]}')),
  pg_temp.shown('{"feed":null,"diaper":null,"estimate":null,"marks":[]}'), 'an empty day is content too');
select is(push_private.widget_content(bad), null, 'unusable: ' || left(coalesce(bad::text, 'nothing'), 60))
from (values (null::jsonb), ('[]'), ('"text"'), ('{}'),
  (pg_temp.shown('{"feeds":null}')), (pg_temp.shown('{"wet":"many"}')), (pg_temp.shown('{"feeds":99999999999}')),
  (pg_temp.shown('{"marks":null}')), (pg_temp.shown('{"marks":[{"at_ms":1,"kind":"pump"}]}')),
  (pg_temp.shown('{"marks":[{"kind":"diaper"}]}')), (pg_temp.shown('{"marks":[{"at_ms":1,"kind":"nursing","side":"up"}]}')),
  (pg_temp.shown('{"marks":[{"at_ms":1,"kind":"bottle","ml":-1}]}')), (pg_temp.shown('{"marks":[{"at_ms":1,"kind":"bottle","ml":"90"}]}')),
  (pg_temp.shown('{"marks":[{"at_ms":1,"kind":"bottle","ml":1e999}]}')), (pg_temp.shown('{"marks":[{"at_ms":1,"kind":"diaper","diaper":"both"}]}')),
  (pg_temp.shown('{"feed":{"at_ms":1,"kind":"growth"}}')), (pg_temp.shown('{"feed":{"kind":"bottle"}}')),
  (pg_temp.shown('{"diaper":{"at_ms":1}}')), (pg_temp.shown('{"estimate":{"at_ms":1}}')),
  (pg_temp.shown(jsonb_build_object('marks', (select jsonb_agg('{"at_ms":1,"kind":"diaper"}'::jsonb)
    from generate_series(1, 49)))))) t(bad);

select is(push_private.widget_content(pg_temp.shown(jsonb_build_object('complete', said))),
  case when said = 'true' then pg_temp.shown('{"complete":true}') else pg_temp.shown() end, 'complete: ' || said::text)
from unnest(array['true','false','"true"','1','null','{}']::jsonb[]) said;

-- Entry and content in one request.
select gen_random_uuid() as e1, gen_random_uuid() as e2, gen_random_uuid() as e3, gen_random_uuid() as e4,
       gen_random_uuid() as e5, gen_random_uuid() as e6, gen_random_uuid() as e7 \gset
set local role authenticated;
select pg_temp.sign_in(:'owner', :'phone');
select ok(pg_temp.add(:'log', array[:'e1',:'e2']::uuid[], :'cg', null, pg_temp.shown()), 'the first entries of a log');
reset role;
select is(array(select id from events where log_id = :'log' order by created_at), array[:'e1',:'e2']::uuid[],
  'stored in the order sent');
select is(pg_temp.reads('partner'), pg_temp.shown(), 'the other phone''s widget key reads the content');
select is((select (last_feed_at_ms, last_diaper_at_ms) from read_widget(sha256('partner'))), (2000::bigint, 3000::bigint),
  'and the same times as before');
select is(pg_temp.reads('stranger'), null, 'a key never reads another log');
select is(array(select skip_pair from push_private.marks where not bg),
  array[sha256(convert_to(:'owner' || ':' || :'phone', 'UTF8'))], 'widgets wake once, the writer''s own is skipped');
select pg_temp.woken();

delete from summary where log_id = :'log';
set local role authenticated;
select put_summary(:'log', jsonb_build_object('content', pg_temp.shown(), 'through', :'e2', 'last_feed_at_ms', 1), 1, 0);
reset role;
select is((select (last_feed_at_ms, last_diaper_at_ms) from read_widget(sha256('partner'))), (2000::bigint, 3000::bigint),
  'the times come from the content: never missing, never different');
select is(pg_temp.woken(), 1::bigint, 'and wake widgets');

-- The reply got lost. The phone sends the same again.
set local role authenticated;
select ok(pg_temp.add(:'log', array[:'e1',:'e2']::uuid[], :'cg', null, pg_temp.shown()), 'a retry is complete again');
reset role;
select is((select count(*) from events where log_id = :'log'), 2::bigint, 'and adds nothing');
select is(pg_temp.reads('partner'), pg_temp.shown(), 'content stays');
select is(pg_temp.woken(), 0::bigint, 'and wakes nobody');

-- Someone logged in between.
set local role authenticated;
select pg_temp.sign_in(:'peer', :'partner');
select ok(pg_temp.add(:'log', array[:'e3']::uuid[], :'pcg', :'e2', pg_temp.shown('{"feeds":2}')), 'the partner is up to date');
select pg_temp.sign_in(:'owner', :'phone');
select ok(not pg_temp.add(:'log', array[:'e4']::uuid[], :'cg', :'e2', pg_temp.shown('{"feeds":2}')), 'content from a phone that missed one is not stored');
select ok(not pg_temp.add(:'log', array[:'e4']::uuid[], :'cg', unknown, pg_temp.shown('{"feeds":2}')), 'nor does one that saw nothing yet')
from unnest(array[null, gen_random_uuid()]) unknown;
reset role;
select ok(exists(select from events where id = :'e4'), 'its entry is stored all the same');
select is(pg_temp.reads('partner'), null, 'content without the newest entry is never given out');
set local role authenticated;
select put_summary(:'log', pg_temp.fields(pg_temp.shown('{"feeds":2}')) || jsonb_build_object('through', :'e3'), nextval('pg_temp.clock'), 0);
reset role;
select is(pg_temp.reads('partner'), null, 'nor accepted later');
set local role authenticated;
select put_summary(:'log', pg_temp.fields(pg_temp.shown('{"feeds":3}')) || jsonb_build_object('through', upper(:'e4')), 0, 0);
reset role;
select is(pg_temp.reads('partner'), pg_temp.shown('{"feeds":3}'),
  'after catching up the phone publishes it, whatever its clock says');
select pg_temp.woken();

-- A build without content.
set local role authenticated;
select pg_temp.sign_in(:'peer', :'partner');
select put_summary(:'log', '{"last_feed_at_ms":1,"last_diaper_at_ms":1}', 1000, 0);
reset role;
select is((select to_jsonb(s) - 'updated_at_ms' from read_widget(sha256('phone')) s), jsonb_build_object(
    'last_feed_at_ms',2000,'last_diaper_at_ms',3000,'nursing_since_ms',null,'content',pg_temp.shown('{"feeds":3}')),
  'publishing again after a catch-up can''t replace content that covers the log, nor its times');
select is(pg_temp.woken(), 0::bigint, 'and wakes nobody');
set local role authenticated;
insert into events(log_id, line) values (:'log', pg_temp.line(:'e5', :'pcg'));
select put_summary(:'log', '{"last_feed_at_ms":2500,"last_diaper_at_ms":3000}', 1001, 0);
reset role;
select is((select to_jsonb(s) - 'updated_at_ms' from read_widget(sha256('phone')) s), jsonb_build_object(
    'last_feed_at_ms',2500,'last_diaper_at_ms',3000,'nursing_since_ms',null,'content',null),
  'its new entry leaves the times only');
select is((select content from summary where log_id = :'log'), null, 'the old content is cleared');
select is(pg_temp.woken(), 1::bigint, 'and wakes the others');
set local role authenticated;
select pg_temp.sign_in(:'owner', :'phone');
select put_summary(:'log', pg_temp.fields(pg_temp.shown()) || jsonb_build_object('through', :'e4'), 5000, 0);
reset role;
select is((select to_jsonb(s) - 'updated_at_ms' from read_widget(sha256('phone')) s), jsonb_build_object(
    'last_feed_at_ms',2500,'last_diaper_at_ms',3000,'nursing_since_ms',null,'content',null),
  'a phone that is behind can''t bring back older times either, whatever its clock says');
set local role authenticated;
select put_summary(:'log', pg_temp.fields(pg_temp.shown()) || jsonb_build_object('through', :'e5'), 1, 0);
reset role;
select is(pg_temp.woken(), 1::bigint, 'the next phone with content fills the widgets in');

-- Whole or not at all.
set local role authenticated;
select throws_ok(format('select add_events(%L, array[pg_temp.line(%L,%L), ''{"v":2}''], %L, ''{}'', 1, 0)',
  :'log', :'e6', :'cg', :'e5'), '22023', null, 'one bad line refuses the request');
select throws_ok(format('select add_events(%L, array[pg_temp.line(%L,%L)], %L, ''{}'', 1, 0)', :'log', :'e6', :'pcg', :'e5'),
  '23514', null, 'another member''s entry keeps its own code');
select throws_ok(format('select add_events(%L, array[pg_temp.line(%L,%L,''diaper'')], %L, ''{}'', 1, 0)', :'log', :'e5', :'pcg', :'e5'),
  '23505', null, 'a used ID keeps its own code');
select throws_ok(format('select add_events(%L, %L::text[], null, ''{}'', 1, 0)', :'log', bad), '22023', null, 'no lines, no request')
from unnest(array['{}', null]) bad;
select throws_ok(format('select add_events(%L, array[pg_temp.line(%L,%L)], null, ''{}'', 1, 0)', :'other_log', :'e6', :'cg'),
  '42501', null, 'not in that log');
reset role;
select is(pg_temp.reads('phone'), pg_temp.shown(), 'refused requests change no content');
set local role authenticated;
select ok(pg_temp.add(:'log', array[:'e6']::uuid[], :'cg', :'e5', '{"note":"n"}'), 'unusable content never costs the entry');
reset role;
select ok(exists(select from events where id = :'e6') and pg_temp.reads('phone') is null, 'the entry is there, the content is not');
create temporary table damaged as select n, gen_random_uuid() as id, bad::jsonb as fields
  from unnest(array[null, 'null', '[]', '"text"', '{"last_feed_at_ms":"soon"}']) with ordinality t(bad, n);
grant select on damaged to authenticated;
set local role authenticated;
select ok(not add_events(:'log', array[pg_temp.line(id, :'cg')], :'e6', fields, 1, 0), 'unusable fields: ' || coalesce(fields::text, 'none'))
from damaged where n = 1;
select ok(not add_events(:'log', array[pg_temp.line(id, :'cg')], (select id from damaged where n = d.n - 1), fields, 1, 0),
  'unusable fields: ' || coalesce(fields::text, 'none'))
from damaged d where n > 1 order by n;
select ok(not add_events(:'log', array[pg_temp.line(id, :'cg')], id, pg_temp.fields(pg_temp.shown()), null, 0), 'no clock')
from damaged where n = 5;
reset role;
select is((select count(*) from events join damaged using (id)), 5::bigint, 'nor do unusable fields');

-- What wakes a widget. The last feed and diaper keep their times throughout.
create function pg_temp.publish(p_log uuid, p_by uuid, p_change jsonb, p_type text default 'correction') returns bigint
language plpgsql as $$
declare
  seen uuid := (select id from events where log_id = p_log order by created_at desc limit 1);
begin
  perform pg_temp.woken();
  if not pg_temp.add(p_log, array[gen_random_uuid()], p_by, seen, pg_temp.shown(p_change), p_type) then return -1; end if;
  return pg_temp.woken();
end;
$$;
select pg_temp.publish(:'log', :'cg', '{}');
select is(pg_temp.publish(:'log', :'cg', change), wakes, what)
from (values
  (1, '{"bottle_ml":90,"feed":{"at_ms":2000,"kind":"bottle","side":null,"ml":90}}'::jsonb, 1::bigint, 'an edited amount wakes widgets'),
  (2, '{}', 1, 'so does undoing it'),
  (3, '{"diaper":{"at_ms":3000,"kind":"dirty"},"wet":0,"dirty":1}', 1, 'an edited diaper kind'),
  (4, '{}', 1, 'and back'),
  (5, '{"marks":[{"at_ms":1500,"kind":"nursing","side":"left"},{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5},{"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet"}],"feeds":2}', 1, 'an earlier feed'),
  (6, '{}', 1, 'its removal'),
  (6.1, '{"marks":[{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5},{"at_ms":2900,"kind":"diaper","side":null,"diaper":"wet"},{"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet"}]}', 1, 'a mark from before midnight'),
  (6.2, '{}', 1, 'and its removal, with the same totals'),
  (6.3, '{"marks":[{"at_ms":2000,"kind":"bottle","side":null,"ml":90},{"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet"}]}', 1, 'an amount edited before midnight'),
  (6.4, '{"marks":[{"at_ms":2000,"kind":"bottle","side":null,"ml":120.5},{"at_ms":3000,"kind":"diaper","side":null,"diaper":"mixed"}]}', 1, 'a diaper kind edited before midnight'),
  (6.5, '{}', 1, 'and back'),
  (6.6, '{"complete":true}', 1, 'the marks are complete from now on'),
  (6.7, '{"complete":true}', 0, 'and still are'),
  (7, '{"complete":true,"since_ms":2500,"marks":[{"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet"}]}', 0, 'a mark that only got too old changes nothing a widget shows'),
  (8, '{"complete":true,"since_ms":2500,"marks":[{"at_ms":3000,"kind":"diaper","side":null,"diaper":"wet"}],"day_ms":86400500,"feeds":0,"bottle_ml":0,"wet":0}', 0, 'nor does a new day'),
  (9, '{}', 1, 'something had to be left out: totals must hide')
) t(n, change, wakes, what) order by n;

-- Without `complete`, the same content can hide a new total.
select is(pg_temp.publish(:'log', :'cg', '{}', type), wakes, 'the same incomplete content, ' || type)
from (values ('bottle', 1::bigint), ('diaper', 1), ('nursingStart', 1), ('nursingStop', 1), ('stopUndone', 1), ('correction', 1),
  ('note', 0), ('growth', 0), ('pump', 0), ('pumpStart', 0), ('pumpStop', 0), ('pumpAmount', 0)) t(type, wakes);
select setval('pg_temp.clock', 10000);
select is(pg_temp.publish(:'log', :'cg', null, 'note'), 0::bigint, 'no content any more, after a note');
select pg_temp.publish(:'log', :'cg', '{}');
select is(pg_temp.publish(:'log', :'cg', null), 1::bigint, 'no content any more, after a change: totals must hide');

-- Access ends.
update members set status = 'pending' where log_id = :'log' and user_id = :'peer';
select is_empty($q$select * from read_widget(sha256('partner'))$q$, 'a removed member''s widget reads nothing');
set local role authenticated;
select pg_temp.sign_in(:'peer', :'partner');
select throws_ok(format('select add_events(%L, array[pg_temp.line(%L,%L)], null, ''{}'', 1, 0)', :'log', :'e7', :'pcg'),
  '42501', null, 'and its app adds nothing');
reset role;
update logs set ended_at = now() where id = :'log';
select is_empty($q$select * from read_widget(sha256('phone'))$q$, 'an ended log gives out nothing');
delete from logs where id = :'log';
select is_empty(format('select from summary where log_id = %L', :'log'), 'content goes with its log');

select * from finish();
rollback;
