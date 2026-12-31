begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select gen_random_uuid() as owner, gen_random_uuid() as peer, gen_random_uuid() as log,
       gen_random_uuid() as other, gen_random_uuid() as practice, gen_random_uuid() as cg,
       gen_random_uuid() as pcg, gen_random_uuid() as former, gen_random_uuid() as root \gset
insert into auth.users(id) values (:'owner'), (:'peer');
insert into logs(id,owner_id,practice) values
  (:'log',:'owner',false), (:'other',:'owner',false), (:'practice',:'owner',true);
insert into members(log_id,user_id,caregiver_id,display_name,role,status) values
  (:'log',:'owner',:'cg','A','owner','active'), (:'log',:'peer',:'pcg','B','member','active'),
  (:'other',:'owner',gen_random_uuid(),'A','owner','active'),
  (:'practice',:'owner',gen_random_uuid(),'A','owner','active');
select json_build_object('sub', :'owner', 'role', 'authenticated')::text as owner_claims,
       json_build_object('sub', :'peer', 'role', 'authenticated')::text as peer_claims \gset
create function pg_temp.line(id uuid, by_id uuid, type text default 'bottle', extra jsonb default '{}')
returns text language sql as $$
  select (jsonb_build_object('v',2,'id',id,'type',type,'at',1,'by',by_id,'hlc','[1,0]'::jsonb) || extra)::text;
$$;

set local role authenticated;
set local request.jwt.claims to :'peer_claims';
insert into events(log_id,line) values (:'log', pg_temp.line(:'root', :'pcg'));
set local request.jwt.claims to :'owner_claims';
select lives_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', pg_temp.line(gen_random_uuid(), author)),
                label || ' author accepted')
  from (values (null::uuid, 'unknown'), (:'cg'::uuid, 'own'), (:'former'::uuid, 'former')) t(author, label);
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', pg_temp.line(gen_random_uuid(), :'pcg')),
                 '23514', null, 'nobody logs under another current member''s name');
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'practice', pg_temp.line(gen_random_uuid(), :'former')),
                 '42501', null, 'a practice log stays strict');

select lives_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', pg_temp.line(:'root', :'pcg')),
                'the same line again changes nothing, whoever sends it');
select is((select created_by from events where id = :'root'), :'peer'::uuid, 'and keeps its first uploader');
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', pg_temp.line(:'root', :'cg', 'diaper')),
                 '23505', null, 'a different line never replaces a stored one');

insert into events(log_id,line) select :'log', pg_temp.line(gen_random_uuid(), null, 'nursingSwitch', jsonb_build_object('n', n))
  from generate_series(1,120) n;
select is((select array_agg((line::jsonb->>'n')::int order by created_at) from events where line::jsonb ? 'n'),
          (select array_agg(n) from generate_series(1,120) n), 'one upload keeps its order');
select ok((select min(created_at) from events where line::jsonb ? 'n')
          > (select max(created_at) from events where log_id = :'log' and not line::jsonb ? 'n'),
          'and comes after everything already there');
select throws_ok(format('insert into events(log_id,line) values (%L,%L), (%L,%L)',
                        :'log', pg_temp.line(gen_random_uuid(), null), :'other', pg_temp.line(gen_random_uuid(), null)),
                 '22023', 'One log per request', 'one request, one log');
reset role;
update members set status = 'pending' where log_id = :'log' and user_id = :'owner';
set local role authenticated;
select throws_ok(format('insert into events(log_id,line) values (%L,%L)', :'log', pg_temp.line(:'root', :'pcg')),
                 '42501', null, 'a former member can''t repeat a line either');
reset role;

select * from finish();
rollback;
