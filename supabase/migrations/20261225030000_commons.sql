-- The commons: pieces people have published from SlowClaw, readable by everyone.
--   commons_authors   the public name of someone who publishes
--   commons_pieces    one published block, copied as it was when its owner tapped Publish
--   commons_reports   someone says a piece should not be here
--   commons_mutes     authors a reader does not want to see
-- Published pieces travel; journals never do. Matching happens on the reader's side: their own works
-- agent (docs/discovery-agent.md) reads the commons and compares it with their ideas. Authors are not
-- told who was matched. slowclaw.social/commons/ is built from these tables by tools/commons/build.mjs.
--
-- Account ids are never readable: the columns that hold them are not granted to anyone.
-- Clients write only through the functions at the end.

create table public.commons_authors (
  user_id uuid primary key references auth.users(id) on delete cascade,
  id text not null unique check (id ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  name text not null check (length(btrim(name)) between 1 and 80),
  url text check (url is null or (url ~ '^https://[^\s"<>]+$' and length(url) <= 300)),
  created_at timestamptz not null default now()
);

create table public.commons_pieces (
  id text primary key check (id ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(id) <= 100),
  user_id uuid not null references auth.users(id) on delete cascade,
  block_id text not null,
  author text not null references public.commons_authors(id) on update cascade on delete cascade,
  work_title text not null default '' check (length(work_title) <= 300),
  kind text not null,
  title text not null check (length(btrim(title)) between 1 and 300),
  body text not null default '' check (length(body) <= 50000),
  svg text, -- copied from blocks.svg, which has the safety check
  caption text not null default '' check (length(caption) <= 1000),
  -- For readers and their agents: what it says, and the public subjects it touches.
  summary text not null check (length(btrim(summary)) between 1 and 600),
  ideas text[] not null check (cardinality(ideas) between 1 and 8),
  -- Where else the author has published it.
  link text check (link is null or (link ~ '^https://[^\s"<>]+$' and length(link) <= 500)),
  -- The film stays in the private bucket; the commons-film function hands out links while the piece is live.
  video text,
  has_film boolean generated always as (video is not null) stored,
  status text not null default 'live' check (status in ('live', 'held', 'withdrawn')),
  status_at timestamptz not null default now(),
  published_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, block_id)
);
create index commons_pieces_newest on public.commons_pieces (published_at desc) where status = 'live';
create index commons_pieces_author on public.commons_pieces (author);

create table public.commons_reports (
  id bigint generated always as identity primary key,
  piece_id text not null references public.commons_pieces(id) on delete cascade,
  reporter uuid references auth.users(id) on delete set null, -- null: a visitor of the website
  reason text not null check (reason in ('harmful', 'private', 'copied', 'spam', 'other')),
  note text not null default '' check (length(note) <= 1000),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);
create index commons_reports_piece on public.commons_reports (piece_id);
create index commons_reports_reporter on public.commons_reports (reporter);

create table public.commons_mutes (
  user_id uuid not null references auth.users(id) on delete cascade,
  author text not null references public.commons_authors(id) on update cascade on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, author)
);
create index commons_mutes_author on public.commons_mutes (author);

-- Which piece a block became, and which piece a find in Discover points to.
alter table public.blocks add column commons_id text;
alter table public.finds add column commons_id text;
create index finds_commons on public.finds (commons_id) where commons_id is not null;

alter table public.commons_authors enable row level security;
alter table public.commons_pieces enable row level security;
alter table public.commons_reports enable row level security;
alter table public.commons_mutes enable row level security;

create policy commons_pieces_read on public.commons_pieces for select to anon, authenticated
  using (status = 'live');
create policy commons_authors_read on public.commons_authors for select to anon, authenticated
  using (exists (select 1 from public.commons_pieces p where p.author = commons_authors.id));

revoke all on public.commons_authors, public.commons_pieces, public.commons_reports, public.commons_mutes from anon, authenticated;
grant select (id, name, url) on public.commons_authors to anon, authenticated;
grant select (id, author, work_title, kind, title, body, svg, caption, summary, ideas, link, has_film, status, published_at, updated_at)
  on public.commons_pieces to anon, authenticated;

-- A piece that is no longer live leaves every reader's Discover too.
create function public.commons_piece_gone()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' or (new.status <> 'live' and old.status = 'live') then
    update public.finds set deleted = true, updated_at = greatest(now(), updated_at)
    where commons_id = old.id and not deleted;
  end if;
  return null;
end;
$$;
create trigger commons_pieces_gone after update of status or delete on public.commons_pieces
  for each row execute function public.commons_piece_gone();

-- For the agent: put a block into the commons, or update its piece. Refuses anything the owner has
-- not tapped Publish on, or that changed after that tap.
create function public.commons_publish(p_user uuid, p_block text, p_summary text, p_ideas text[])
returns text
language plpgsql
set search_path = ''
as $$
declare
  b public.blocks;
  w public.works;
  writer text;
  approved timestamptz;
  made timestamptz;
  was public.commons_pieces;
  slug text;
begin
  select * into b from public.blocks where user_id = p_user and id = p_block and action = 'publish' and not deleted;
  if not found then raise exception 'no block to publish'; end if;
  select * into w from public.works where user_id = p_user and id = b.work_id and not deleted;
  if not found then raise exception 'no work'; end if;
  select id into writer from public.commons_authors where user_id = p_user;
  if writer is null then raise exception 'no public name yet'; end if;
  select max(updated_at) into approved from public.block_reactions
  where user_id = p_user and block_id = p_block and kind = 'approve' and not deleted;
  if approved is null then raise exception 'not approved'; end if;
  if approved < b.revised_at then raise exception 'text is newer than the approval'; end if;
  if b.video is not null then
    select max(used_at) into made from public.works_video_tickets where user_id = p_user and path = b.video;
    if made is null or approved < made then raise exception 'film is newer than the approval'; end if;
  end if;
  select * into was from public.commons_pieces where user_id = p_user and block_id = p_block;
  if was.status = 'held' then raise exception 'held for review'; end if;
  if was.status = 'withdrawn' and approved < was.status_at then raise exception 'withdrawn by its author'; end if;

  slug := btrim(left(btrim(regexp_replace(lower(b.title), '[^a-z0-9]+', '-', 'g'), '-'), 60), '-');
  slug := case when slug = '' then 'piece' else slug end || '-' || encode(extensions.gen_random_bytes(3), 'hex');
  insert into public.commons_pieces as p
    (id, user_id, block_id, author, work_title, kind, title, body, svg, caption, summary, ideas, link, video)
  values (slug, p_user, p_block, writer, w.title, w.kind, coalesce(nullif(btrim(b.title), ''), w.title), b.body, b.svg,
          b.caption, btrim(p_summary), p_ideas, b.done_url, b.video)
  on conflict (user_id, block_id) do update set
    work_title = excluded.work_title, kind = excluded.kind, title = excluded.title, body = excluded.body,
    svg = excluded.svg, caption = excluded.caption, summary = excluded.summary, ideas = excluded.ideas,
    link = excluded.link, video = excluded.video, updated_at = now(),
    status_at = case when p.status = 'live' then p.status_at else now() end, status = 'live'
  returning id into slug;
  -- updated_at stays as it is, so the block does not jump to the top of the Feed again.
  update public.blocks set commons_id = slug where user_id = p_user and id = p_block;
  return slug;
end;
$$;

-- For the person who runs SlowClaw, and for the agent to hold something: decides on a piece and closes its reports.
create function public.commons_review(p_piece text, p_live boolean)
returns void
language plpgsql
set search_path = ''
as $$
begin
  update public.commons_pieces set status = case when p_live then 'live' else 'held' end, status_at = now(), updated_at = now()
  where id = p_piece and status <> 'withdrawn' and status <> case when p_live then 'live' else 'held' end;
  update public.commons_reports set reviewed_at = now() where piece_id = p_piece and reviewed_at is null;
end;
$$;

-- For the author: take a piece out of the commons.
create function public.commons_withdraw(p_piece text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  update public.commons_pieces set status = 'withdrawn', status_at = now(), updated_at = now()
  where id = p_piece and user_id = me and status <> 'withdrawn';
  if not found then return false; end if;
  update public.blocks set commons_id = null where user_id = me and commons_id = p_piece;
  return true;
end;
$$;

-- For anyone: say that a piece should not be here. Three different accounts take it down until it is reviewed.
create function public.commons_report(p_piece text, p_reason text, p_note text default '')
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if not exists (select 1 from public.commons_pieces where id = p_piece and status = 'live') then return; end if;
  if me is null then
    -- Visitors are not known, so there is only room for so many open reports from them.
    if (select count(*) from public.commons_reports where piece_id = p_piece and reporter is null and reviewed_at is null) >= 20
      or (select count(*) from public.commons_reports where reporter is null and created_at > now() - interval '1 day') >= 200
    then return; end if;
  elsif exists (select 1 from public.commons_reports where piece_id = p_piece and reporter = me and reviewed_at is null) then
    return;
  end if;
  insert into public.commons_reports (piece_id, reporter, reason, note)
  values (p_piece, me, p_reason, left(coalesce(p_note, ''), 1000));
  if (select count(distinct reporter) from public.commons_reports where piece_id = p_piece and reviewed_at is null) >= 3 then
    update public.commons_pieces set status = 'held', status_at = now(), updated_at = now() where id = p_piece;
  end if;
end;
$$;

-- For a reader: nothing more from this piece's author.
create function public.commons_mute(p_piece text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  who text := (select author from public.commons_pieces where id = p_piece);
begin
  if me is null or who is null then return; end if;
  insert into public.commons_mutes (user_id, author) values (me, who) on conflict do nothing;
  update public.finds set deleted = true, updated_at = greatest(now(), updated_at)
  where user_id = me and not deleted and commons_id in (select id from public.commons_pieces where author = who);
end;
$$;

-- For the commons-film function: where the film of a live piece is.
create function public.commons_film(p_piece text)
returns text
language sql
stable
set search_path = ''
as $$
  select video from public.commons_pieces where id = p_piece and status = 'live';
$$;

revoke all on function public.commons_piece_gone() from public, anon, authenticated;
revoke all on function public.commons_publish(uuid, text, text, text[]) from public, anon, authenticated, service_role;
revoke all on function public.commons_review(text, boolean) from public, anon, authenticated, service_role;
revoke all on function public.commons_film(text) from public, anon, authenticated;
revoke all on function public.commons_withdraw(text), public.commons_mute(text) from public, anon;
revoke all on function public.commons_report(text, text, text) from public;
grant execute on function public.commons_film(text) to service_role;
grant select on public.commons_pieces to service_role;
grant execute on function public.commons_withdraw(text), public.commons_mute(text) to authenticated;
grant execute on function public.commons_report(text, text, text) to anon, authenticated;
