-- Finds for everyone: the public half of a card in Discover, made once and shown on slowclaw.social/commons/finds/.
-- A card says what a page on the web says, and that part suits anybody. Why it matters to the owner, the question to them, the
-- ideas and journals behind it, and whose Discover it came from are never copied: there is no column for them.
create table public.commons_finds (
  id text primary key check (id ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(id) <= 100),
  url text not null unique check (url ~ '^https://[^\s"<>]+$' and length(url) <= 1000),
  title text not null check (length(btrim(title)) between 1 and 300), -- as published
  source text not null check (length(btrim(source)) between 1 and 200),
  author text not null default '' check (length(author) <= 200),
  format text not null check (format in ('article', 'essay', 'news', 'paper', 'video', 'podcast', 'book')),
  minutes integer check (minutes is null or minutes between 1 and 2000),
  published_on date,
  hook text not null check (length(btrim(hook)) between 1 and 200),
  gist text not null check (length(btrim(gist)) between 1 and 1000),
  svg text check (svg is null or public.svgs_ok(jsonb_build_array(svg))),
  slides jsonb check (slides is null or (svg is not null and public.svgs_ok(slides) and octet_length(slides::text) <= 250000)),
  starts_at integer check (starts_at is null or starts_at between 0 and 86400),
  -- The public subjects it touches, in general words.
  topics text[] not null check (cardinality(topics) between 1 and 5),
  status text not null default 'live' check (status in ('live', 'held')),
  shared_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index commons_finds_newest on public.commons_finds (shared_at desc) where status = 'live';

alter table public.commons_finds enable row level security;
create policy commons_finds_read on public.commons_finds for select to anon, authenticated using (status = 'live');
revoke all on public.commons_finds from anon, authenticated;
grant select on public.commons_finds to anon, authenticated;

-- For the works agent: share a card, or bring the shared one up to date. There is one card for each address.
create function public.commons_share_find(p_user uuid, p_find text, p_topics text[])
returns text
language plpgsql
set search_path = ''
as $$
declare
  f public.finds;
  slug text;
begin
  select * into f from public.finds where user_id = p_user and id = p_find and not deleted;
  if not found then raise exception 'no such find'; end if;
  if f.commons_id is not null then raise exception 'already in the commons as a piece'; end if;
  if btrim(f.hook) = '' or btrim(f.gist) = '' or btrim(f.source) = '' then raise exception 'needs a hook, a gist and a source'; end if;
  if f.svg is null and f.url !~ '^https://((www\.|m\.)?youtube\.com|youtu\.be)/' then raise exception 'needs a picture'; end if;
  if exists (select 1 from public.find_reactions r where r.user_id = p_user and r.find_id = p_find and r.kind = 'down' and not r.deleted) then
    raise exception 'turned down by the owner';
  end if;
  slug := btrim(left(btrim(regexp_replace(lower(f.hook), '[^a-z0-9]+', '-', 'g'), '-'), 60), '-');
  slug := case when slug = '' then 'find' else slug end || '-' || encode(extensions.gen_random_bytes(3), 'hex');
  insert into public.commons_finds as c
    (id, url, title, source, author, format, minutes, published_on, hook, gist, svg, slides, starts_at, topics)
  values (slug, f.url, f.title, f.source, f.author, f.format, f.minutes, f.published_on, btrim(f.hook), btrim(f.gist), f.svg, f.slides, f.starts_at, p_topics)
  on conflict (url) do update set
    title = excluded.title, source = excluded.source, author = excluded.author, format = excluded.format, minutes = excluded.minutes,
    published_on = excluded.published_on, hook = excluded.hook, gist = excluded.gist, svg = excluded.svg, slides = excluded.slides,
    starts_at = excluded.starts_at, topics = excluded.topics, updated_at = now()
  returning id into slug;
  return slug;
end;
$$;

-- Take a card down (false) or put it back (true). It stays down when it is shared again.
create function public.commons_review_find(p_id text, p_live boolean)
returns void
language sql
set search_path = ''
as $$
  update public.commons_finds set status = case when p_live then 'live' else 'held' end, updated_at = now() where id = p_id;
$$;

revoke all on function public.commons_share_find(uuid, text, text[]), public.commons_review_find(text, boolean)
  from public, anon, authenticated, service_role;
