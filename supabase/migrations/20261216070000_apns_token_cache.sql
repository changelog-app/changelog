create table public.apns_token_cache (
  id integer primary key check (id = 1),
  jwt text not null,
  issued_at timestamptz not null
);

alter table public.apns_token_cache enable row level security;
revoke all on public.apns_token_cache from public, anon, authenticated;
grant select, insert, update on public.apns_token_cache to service_role;
