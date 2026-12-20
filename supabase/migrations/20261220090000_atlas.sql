-- Idea atlas: every idea and project, and the journal moments that moved them.
-- Shaped like Unity Ontology (Unity Catalog OSS) so it can be exported to it as is:
--   atlas_domains   areas of work (a big project and all its pieces share one domain)
--   atlas_pages     ideas: the curated, modeled layer
--   atlas_snippets  what a journal entry did for one or more ideas: the learned layer
-- Text only, owner-only, last edit wins, like the other tables.

create table public.atlas_domains (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  title text not null default '' check (length(title) <= 120),
  description text not null default '' check (length(description) <= 2000),
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create table public.atlas_pages (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  domain_id text,
  parent_id text,
  title text not null default '' check (length(title) <= 300),
  kind text not null default '' check (length(kind) <= 80),
  status text not null default 'spark'
    check (status in ('spark', 'exploring', 'building', 'shipped', 'parked', 'dead-end')),
  summary text not null default '' check (length(summary) <= 4000),
  -- [{"label": "Repo", "url": "https://..."}]; clients show https links only.
  links jsonb not null default '[]'::jsonb check (jsonb_typeof(links) = 'array' and octet_length(links::text) <= 20000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create table public.atlas_snippets (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  -- The journal entry it came from; null for notes written straight into the atlas.
  journal_id text,
  page_ids text[] not null default '{}' check (cardinality(page_ids) <= 20),
  type text not null default 'note' check (type in ('progress', 'learning', 'dead-end', 'note')),
  text text not null default '' check (length(text) <= 4000),
  reflection text not null default '' check (length(reflection) <= 2000),
  at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create index atlas_domains_sync on public.atlas_domains (user_id, synced_at);
create index atlas_pages_sync on public.atlas_pages (user_id, synced_at);
create index atlas_snippets_sync on public.atlas_snippets (user_id, synced_at);

create trigger atlas_domains_touch before insert or update on public.atlas_domains
  for each row execute function public.touch_synced();
create trigger atlas_pages_touch before insert or update on public.atlas_pages
  for each row execute function public.touch_synced();
create trigger atlas_snippets_touch before insert or update on public.atlas_snippets
  for each row execute function public.touch_synced();

alter table public.atlas_domains enable row level security;
alter table public.atlas_pages enable row level security;
alter table public.atlas_snippets enable row level security;

create policy atlas_domains_owner on public.atlas_domains for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy atlas_pages_owner on public.atlas_pages for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy atlas_snippets_owner on public.atlas_snippets for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on public.atlas_domains, public.atlas_pages, public.atlas_snippets from anon;
grant select, insert, update, delete on public.atlas_domains, public.atlas_pages, public.atlas_snippets to authenticated;
