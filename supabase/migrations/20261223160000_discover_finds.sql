-- Discover: things from the outside world, chosen for the ideas in the atlas.
--   finds           one article, essay, paper, talk or book, with why it matters to an idea
--   find_reactions  the owner's response: up (keep), down (not for me), a note, or that it was opened
--   discover_runs   one row per look by the works agent, with every search it sent
-- The works agent (docs/discovery-agent.md) writes finds and runs; apps and the website only
-- read them. The owner writes reactions; the agent reads them on its next run.

create table public.finds (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  -- gap: what an idea is missing; extend: where it could go next; challenge: a good reason to think again.
  role text not null check (role in ('gap', 'extend', 'challenge')),
  page_ids text[] not null check (cardinality(page_ids) between 1 and 5),
  journal_ids text[] not null default '{}' check (cardinality(journal_ids) <= 20),
  title text not null check (length(title) between 1 and 300),
  url text not null check (url ~ '^https://[^\s]+$' and length(url) <= 1000),
  source text not null default '' check (length(source) <= 200),
  author text not null default '' check (length(author) <= 200),
  format text not null default 'article' check (format in ('article', 'essay', 'news', 'paper', 'video', 'podcast', 'book')),
  minutes integer check (minutes is null or minutes between 1 and 2000),
  published_on date,
  -- What it says, why it matters to the owner's idea, and a question to journal about.
  gist text not null default '' check (length(gist) <= 1000),
  why text not null default '' check (length(why) <= 1000),
  question text not null default '' check (length(question) <= 300),
  -- Place in Discover, 1 at the top. The agent ranks every unopened find again on each run.
  rank integer check (rank is null or rank between 1 and 1000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id),
  -- The same thing is never brought twice.
  unique (user_id, url)
);

create table public.find_reactions (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  find_id text not null,
  kind text not null check (kind in ('up', 'down', 'note', 'opened')),
  note text not null default '' check (length(note) <= 4000),
  -- For 'opened': how long it stayed open in the app.
  seconds integer not null default 0 check (seconds between 0 and 1000000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create table public.discover_runs (
  user_id uuid not null references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  journals_until timestamptz,
  reactions_until timestamptz,
  -- Every search sent to the web, word for word, so the owner can see what left.
  searches text[] not null default '{}' check (cardinality(searches) <= 60),
  summary text not null default '' check (length(summary) <= 4000),
  session_url text check (session_url is null or session_url ~ '^https://claude\.ai/code/session_[A-Za-z0-9]+$'),
  primary key (user_id, id)
);

create index finds_sync on public.finds (user_id, synced_at);
create index find_reactions_sync on public.find_reactions (user_id, synced_at);

create trigger finds_touch before insert or update on public.finds
  for each row execute function public.touch_synced();
create trigger find_reactions_touch before insert or update on public.find_reactions
  for each row execute function public.touch_synced();

alter table public.finds enable row level security;
alter table public.find_reactions enable row level security;
alter table public.discover_runs enable row level security;

create policy finds_owner_read on public.finds for select to authenticated
  using (user_id = (select auth.uid()));
create policy find_reactions_owner on public.find_reactions for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy discover_runs_owner_read on public.discover_runs for select to authenticated
  using (user_id = (select auth.uid()));

revoke all on public.finds, public.find_reactions, public.discover_runs from anon, authenticated;
grant select on public.finds, public.discover_runs to authenticated;
grant select, insert, update on public.find_reactions to authenticated;
