-- Books: pieces that belong together, in order, under one cover.
--   A work of kind script, book, essay, document, email or game is a collection. Works of kind card, post and video only
--   hold single pieces, so they are none.
--   blocks.book_id, book_position   a piece from another work that was gathered into this collection. It keeps its own work,
--                                   which says what kind of piece it is and where else it is published.
--   blocks.gathers                  makes the block an idea for a book: these pieces, in this order. The work it lies in is the
--                                   book as it would be: title, summary, cover, gaps. It has no pieces until the owner agrees.
--   works.gaps                      what a book still misses. For the owner only, never public.
--   book_save                       for the owner's app: makes a book, says yes to an idea, or changes title and order
--   commons_collections             the public side: it exists for readers as long as one piece in it is live

alter table public.works add column gaps text not null default '' check (length(gaps) <= 1000);
alter table public.blocks
  add column book_id text,
  add column book_position double precision,
  add column gathers text[] check (gathers is null or cardinality(gathers) between 2 and 100);
create index blocks_book on public.blocks (user_id, book_id) where book_id is not null;

-- An idea is not a piece, whether for a clip or for a book.
create or replace function public.block_is_piece(b public.blocks)
returns boolean
language sql
immutable
set search_path = ''
as $$ select not b.deleted and b.gathers is null and not (b.stage = 'video' and b.video is null and b.clip is null); $$;

create function public.is_collection(p_kind text)
returns boolean
language sql
immutable
set search_path = ''
as $$ select p_kind not in ('card', 'post', 'video'); $$;

create table public.commons_collections (
  id text primary key check (id ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(id) <= 100),
  user_id uuid not null references auth.users(id) on delete cascade,
  -- The owner's work. One that exists only on a phone starts with "open:".
  work_id text not null check (length(work_id) between 1 and 200),
  author text not null references public.commons_authors(id) on update cascade on delete cascade,
  kind text not null,
  title text not null check (length(btrim(title)) between 1 and 300),
  summary text not null default '' check (length(summary) <= 2000),
  -- The cover drawing, with the same safety check as works.cover.
  svg text check (svg is null or (
    length(svg) <= 30000
    and svg ~* '^\s*<svg[\s>]'
    and regexp_replace(svg, 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
        !~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)'
  )),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, work_id)
);
create index commons_collections_author on public.commons_collections (author);

alter table public.commons_pieces
  add column collection_id text references public.commons_collections(id) on update cascade on delete set null,
  add column position double precision not null default 0;
create index commons_pieces_collection on public.commons_pieces (collection_id) where collection_id is not null;

alter table public.commons_collections enable row level security;
create policy commons_collections_read on public.commons_collections for select to anon, authenticated
  using (exists (select 1 from public.commons_pieces p where p.collection_id = commons_collections.id and p.status = 'live'));
revoke all on public.commons_collections from anon, authenticated;
grant select (id, author, kind, title, summary, svg, updated_at) on public.commons_collections to anon, authenticated;
grant select (collection_id, position) on public.commons_pieces to anon, authenticated;

-- Puts a collection's public side in step with it. Does nothing while no piece of it has ever been published.
create function public.commons_collection_put(p_user uuid, p_work text, p_kind text, p_title text, p_summary text, p_svg text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  writer text := (select id from public.commons_authors where user_id = p_user);
  slug text;
begin
  if writer is null then return null; end if;
  update public.commons_collections set kind = p_kind, title = p_title, summary = p_summary, svg = p_svg, updated_at = now()
  where user_id = p_user and work_id = p_work returning id into slug;
  if found then return slug; end if;
  slug := btrim(left(btrim(regexp_replace(lower(p_title), '[^a-z0-9]+', '-', 'g'), '-'), 60), '-');
  if slug = '' then slug := 'collection'; end if;
  if exists (select 1 from public.commons_collections where id = slug) then
    slug := slug || '-' || encode(extensions.gen_random_bytes(3), 'hex');
  end if;
  insert into public.commons_collections (id, user_id, work_id, author, kind, title, summary, svg)
  values (slug, p_user, p_work, writer, p_kind, p_title, p_summary, p_svg);
  return slug;
end;
$$;

-- The same for a work in the database, with the place of each published piece in it.
create function public.commons_gather(p_user uuid, p_work text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  w public.works;
  slug text;
begin
  select * into w from public.works where user_id = p_user and id = p_work and not deleted;
  if not found or not exists (
    select 1 from public.commons_pieces p join public.blocks b on b.user_id = p.user_id and b.id = p.block_id
    where p.user_id = p_user and coalesce(b.book_id, b.work_id) = p_work
  ) then return; end if;
  if public.is_collection(w.kind) then
    slug := public.commons_collection_put(p_user, w.id, w.kind, coalesce(nullif(btrim(w.title), ''), 'Untitled'), w.summary, w.cover);
  end if;
  update public.commons_pieces p set collection_id = slug, work_title = w.title,
    position = case when b.book_id is null then b.position else coalesce(b.book_position, 0) end
  from public.blocks b
  where p.user_id = p_user and b.user_id = p_user and b.id = p.block_id and coalesce(b.book_id, b.work_id) = p_work;
end;
$$;

-- For the owner's app. p_work null: a new book. Else a collection of theirs, or the work of an idea, which this says yes to.
-- p_blocks is the whole book in order. Pieces that are gone are skipped; a collection's own pieces can only change places.
-- Empty takes a gathered book apart: its pieces go back to where they were.
create function public.book_save(p_work text, p_title text, p_blocks text[])
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  book text := p_work;
  clean text := btrim(regexp_replace(coalesce(p_title, ''), '\s+', ' ', 'g'));
  before text[];
  x text;
begin
  if me is null then raise exception 'NOT_SIGNED_IN'; end if;
  if length(clean) not between 1 and 300 then raise exception 'TITLE_MISSING'; end if;
  if coalesce(cardinality(p_blocks), 0) > 200 then raise exception 'TOO_MANY'; end if;
  p_blocks := coalesce(p_blocks, '{}');
  perform pg_advisory_xact_lock(hashtextextended(me::text, 3));
  if not exists (select 1 from public.blocks b where user_id = me and id = any (p_blocks) and public.block_is_piece(b))
    and (cardinality(p_blocks) > 0 or book is null or exists (select 1 from public.blocks where user_id = me and work_id = book and not deleted))
  then raise exception 'NO_PIECES'; end if;
  if book is null then
    if (select count(*) from public.works where user_id = me and created_at > now() - interval '1 day') >= 30 then raise exception 'TOO_MANY'; end if;
    book := 'book-' || encode(extensions.gen_random_bytes(6), 'hex');
    insert into public.works (user_id, id, title, kind) values (me, book, clean, 'book');
  else
    update public.works set title = clean, deleted = cardinality(p_blocks) = 0, updated_at = now()
    where user_id = me and id = book and not deleted and public.is_collection(kind);
    if not found then raise exception 'NO_BOOK'; end if;
  end if;

  -- Where the pieces lay before, or lie again after this.
  select array_agg(distinct w) into before from (
    select case when book_id = book then work_id else coalesce(book_id, work_id) end as w from public.blocks
    where user_id = me and (book_id = book or id = any (p_blocks))) t where w <> book;
  -- updated_at stays as it is: where a piece lies says nothing about the piece.
  update public.blocks set book_id = null, book_position = null
  where user_id = me and book_id = book and not (id = any (p_blocks));
  update public.blocks b set
    position = case when b.work_id = book then o.n * 10 else b.position end,
    book_id = case when b.work_id = book then null else book end,
    book_position = case when b.work_id = book then null else o.n * 10 end
  from (select id, min(n) as n from unnest(p_blocks) with ordinality as t(id, n) group by id) o
  where b.user_id = me and b.id = o.id and public.block_is_piece(b);
  -- The idea has done its work.
  update public.blocks set deleted = true, updated_at = greatest(now(), updated_at)
  where user_id = me and work_id = book and gathers is not null and not deleted;

  foreach x in array coalesce(before, '{}') || book loop perform public.commons_gather(me, x); end loop;
  return book;
end;
$$;

-- For a phone-only account: the book is on the phone, so the phone says how it looks and which pieces are in it.
-- Null while none of them is published. No pieces: the book was taken apart.
create function public.commons_book_mine(p_work text, p_title text, p_summary text, p_svg text, p_blocks text[])
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  slug text;
begin
  if not exists (select 1 from public.sealed_ai_access where user_id = me) then raise exception 'NOT_INVITED'; end if;
  if p_work !~ '^open:book:[a-z0-9-]{1,80}$' or length(btrim(coalesce(p_title, ''))) not between 1 and 300
    or length(coalesce(p_summary, '')) > 2000 or coalesce(cardinality(p_blocks), 0) > 200 then raise exception 'INVALID'; end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 1));
  update public.commons_pieces p set collection_id = null, position = 0, work_title = ''
  from public.commons_collections c
  where p.user_id = me and c.id = p.collection_id and c.work_id = p_work and not (p.block_id = any (coalesce(p_blocks, '{}')));
  if not exists (select 1 from public.commons_pieces where user_id = me and block_id = any (p_blocks) and block_id like 'open:%')
  then return null; end if;
  slug := public.commons_collection_put(me, p_work, 'book', btrim(p_title), btrim(coalesce(p_summary, '')), p_svg);
  update public.commons_pieces p set collection_id = slug, position = o.n * 10, work_title = btrim(p_title)
  from (select id, min(n) as n from unnest(p_blocks) with ordinality as t(id, n) group by id) o
  where p.user_id = me and p.block_id = o.id and p.block_id like 'open:%';
  return slug;
end;
$$;

-- Publishing a piece also puts its collection's page up, or brings it up to date.
create function public.commons_piece_placed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- A piece of a phone-only account has no block here; commons_book_mine places it.
  perform public.commons_gather(new.user_id, (select coalesce(b.book_id, b.work_id) from public.blocks b where b.user_id = new.user_id and b.id = new.block_id));
  return null;
end;
$$;
create trigger commons_pieces_placed after insert or update of body, status on public.commons_pieces
  for each row when (new.status = 'live') execute function public.commons_piece_placed();

revoke all on function public.is_collection(text), public.commons_collection_put(uuid, text, text, text, text, text),
  public.commons_gather(uuid, text), public.commons_piece_placed() from public, anon, authenticated;
revoke all on function public.book_save(text, text, text[]), public.commons_book_mine(text, text, text, text, text[]) from public, anon;
grant execute on function public.book_save(text, text, text[]), public.commons_book_mine(text, text, text, text, text[]) to authenticated;

-- What is published already, under its collection.
select public.commons_gather(user_id, work_id) from (
  select distinct p.user_id, b.work_id from public.commons_pieces p join public.blocks b on b.user_id = p.user_id and b.id = p.block_id) t;
