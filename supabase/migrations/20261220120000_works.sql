-- Works: the finished things that journaling produces, shown in the Feed.
--   works            an artifact (a movie script, a book, an essay, an email, a post), usually for one atlas idea
--   blocks           its meaningful pieces (a scene, a passage, a shot), each at a stage: text, image, 3d, video
--   block_reactions  the owner's response to a block: up, down, a note, or approval to publish
-- The works agent (docs/works-agent.md) writes works and blocks; apps and the website only read them.
-- The owner writes reactions; the agent reads them on its next run. Nothing is sent or published
-- without an approval reaction. Text and small images only; audio never leaves the phone.

create table public.works (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  page_id text,
  title text not null default '' check (length(title) <= 300),
  kind text not null default 'document'
    check (kind in ('script', 'book', 'essay', 'document', 'email', 'post', 'video', 'game')),
  summary text not null default '' check (length(summary) <= 2000),
  published_url text check (published_url is null or (published_url ~ '^https://' and length(published_url) <= 500)),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create table public.blocks (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  work_id text not null,
  parent_id text,
  position double precision not null default 0,
  title text not null default '' check (length(title) <= 300),
  stage text not null default 'text' check (stage in ('text', 'image', '3d', 'video')),
  body text not null default '' check (length(body) <= 50000),
  -- When body last changed, and its earlier versions, oldest first: [{"at": "...", "body": "..."}].
  -- Kept by the blocks_history trigger, so clients can highlight what was added when.
  revised_at timestamptz not null default now(),
  history jsonb not null default '[]'::jsonb check (jsonb_typeof(history) = 'array' and octet_length(history::text) <= 400000),
  -- A small rendering of the block (storyboard frame, quote card) as a data URL.
  image text check (image is null or (image ~ '^data:image/(png|jpeg);base64,' and length(image) <= 700000)),
  caption text not null default '' check (length(caption) <= 1000),
  -- What the owner can do with it: share (share sheet), send (their own mail app), publish (agent, after approval).
  action text not null default 'share' check (action in ('none', 'share', 'send', 'publish')),
  action_to text not null default '' check (length(action_to) <= 500),
  done_at timestamptz,
  done_url text check (done_url is null or (done_url ~ '^https://' and length(done_url) <= 500)),
  journal_ids text[] not null default '{}' check (cardinality(journal_ids) <= 50),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create table public.block_reactions (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 200),
  block_id text not null,
  work_id text not null default '',
  kind text not null check (kind in ('up', 'down', 'note', 'approve')),
  note text not null default '' check (length(note) <= 4000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted boolean not null default false,
  synced_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create or replace function public.blocks_keep_history()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.revised_at := coalesce(new.revised_at, now());
  elsif new.body is distinct from old.body and new.updated_at >= old.updated_at then
    new.history := (
      select coalesce(jsonb_agg(v order by n), '[]'::jsonb)
      from (
        select v, n from jsonb_array_elements(old.history || jsonb_build_array(jsonb_build_object('at', old.revised_at, 'body', old.body)))
          with ordinality as t(v, n)
        order by n desc limit 30
      ) last
    );
    new.revised_at := now();
  else
    new.history := old.history;
    new.revised_at := old.revised_at;
  end if;
  return new;
end;
$$;

create index works_sync on public.works (user_id, synced_at);
create index blocks_sync on public.blocks (user_id, synced_at);
create index block_reactions_sync on public.block_reactions (user_id, synced_at);

-- Triggers run in name order: history first, then the sync stamp.
create trigger blocks_history before insert or update on public.blocks
  for each row execute function public.blocks_keep_history();
create trigger blocks_touch before insert or update on public.blocks
  for each row execute function public.touch_synced();
create trigger works_touch before insert or update on public.works
  for each row execute function public.touch_synced();
create trigger block_reactions_touch before insert or update on public.block_reactions
  for each row execute function public.touch_synced();

alter table public.works enable row level security;
alter table public.blocks enable row level security;
alter table public.block_reactions enable row level security;

create policy works_owner_read on public.works for select to authenticated
  using (user_id = (select auth.uid()));
create policy blocks_owner_read on public.blocks for select to authenticated
  using (user_id = (select auth.uid()));
create policy block_reactions_owner on public.block_reactions for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on public.works, public.blocks, public.block_reactions from anon;
revoke all on public.works, public.blocks from authenticated;
grant select on public.works, public.blocks to authenticated;
grant select, insert, update on public.block_reactions to authenticated;
