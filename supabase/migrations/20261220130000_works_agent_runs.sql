-- One row per run of the works agent (docs/works-agent.md): which journal entries and reactions it
-- considered, so the next run starts where this one stopped. Written by the agent; the owner can read it.

create table public.works_agent_runs (
  user_id uuid not null references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  journals_until timestamptz,
  reactions_until timestamptz,
  journal_ids text[] not null default '{}' check (cardinality(journal_ids) <= 500),
  summary text not null default '' check (length(summary) <= 4000),
  primary key (user_id, id)
);

alter table public.works_agent_runs enable row level security;
create policy works_agent_runs_owner_read on public.works_agent_runs for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.works_agent_runs from anon, authenticated;
grant select on public.works_agent_runs to authenticated;
