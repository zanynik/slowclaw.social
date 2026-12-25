-- The sealed AI relay (supabase/functions/sealed-ai) passes requests from the phone to an open model that
-- runs in a sealed machine. It cannot read them. These tables hold who may use it and how much they did:
-- counts and cost, never text.

create table public.sealed_ai_access (
  user_id uuid primary key references auth.users(id) on delete cascade,
  daily_requests integer not null default 60 check (daily_requests between 0 and 1000),
  created_at timestamptz not null default now()
);

create table public.sealed_ai_usage (
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null default (now() at time zone 'utc')::date,
  requests integer not null default 0,
  prompt_tokens bigint not null default 0,
  completion_tokens bigint not null default 0,
  cost_usd numeric(12, 6) not null default 0,
  primary key (user_id, day)
);

alter table public.sealed_ai_access enable row level security;
alter table public.sealed_ai_usage enable row level security;
create policy sealed_ai_access_owner_read on public.sealed_ai_access for select to authenticated
  using (user_id = (select auth.uid()));
create policy sealed_ai_usage_owner_read on public.sealed_ai_usage for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.sealed_ai_access, public.sealed_ai_usage from public, anon, authenticated;
grant select on public.sealed_ai_access, public.sealed_ai_usage to authenticated;
grant select on public.sealed_ai_access to service_role;
grant select, insert, update on public.sealed_ai_usage to service_role;

-- How many requests the user has left today; null without access.
create function public.sealed_ai_left(p_user uuid)
returns integer
language sql stable
set search_path = ''
as $$
  select greatest(0, a.daily_requests - coalesce(u.requests, 0))
  from public.sealed_ai_access a
  left join public.sealed_ai_usage u on u.user_id = a.user_id and u.day = (now() at time zone 'utc')::date
  where a.user_id = p_user;
$$;

-- Counts one request before it is sent. False: no access, or today's limit is reached.
create function public.sealed_ai_take(p_user uuid)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  allowed integer;
begin
  select daily_requests into allowed from public.sealed_ai_access where user_id = p_user;
  if coalesce(allowed, 0) < 1 then return false; end if;
  insert into public.sealed_ai_usage as u (user_id, requests) values (p_user, 1)
  on conflict (user_id, day) do update set requests = u.requests + 1 where u.requests < allowed;
  return found;
end;
$$;

create function public.sealed_ai_record(p_user uuid, p_prompt bigint, p_completion bigint, p_cost numeric)
returns void
language sql
set search_path = ''
as $$
  update public.sealed_ai_usage
  set prompt_tokens = prompt_tokens + greatest(0, p_prompt),
      completion_tokens = completion_tokens + greatest(0, p_completion),
      cost_usd = cost_usd + greatest(0, p_cost)
  where user_id = p_user and day = (now() at time zone 'utc')::date;
$$;

revoke all on function public.sealed_ai_left(uuid) from public, anon, authenticated;
revoke all on function public.sealed_ai_take(uuid) from public, anon, authenticated;
revoke all on function public.sealed_ai_record(uuid, bigint, bigint, numeric) from public, anon, authenticated;
grant execute on function public.sealed_ai_left(uuid) to service_role;
grant execute on function public.sealed_ai_take(uuid) to service_role;
grant execute on function public.sealed_ai_record(uuid, bigint, bigint, numeric) to service_role;

-- The trial week: only the account the works agent works for.
insert into public.sealed_ai_access (user_id)
select min(user_id::text)::uuid from public.works_agent_runs having count(distinct user_id) = 1;
