-- Slideshows: a piece told in several pictures that people swipe through (docs/works-agent.md, Slideshows).
--   blocks.svg      the first picture, as before, so everything that shows one picture still works
--   blocks.slides   the pictures after it, in order: ["<svg ...>", ...]
-- On a voice clip the same pictures are shown in the video while the owner speaks. clip.cues then says when each
-- of them comes up: ["first words", ...], one per picture after the first.

-- The same rule as the check on blocks.svg, for every picture in the list.
create function public.svgs_ok(p_list jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case when jsonb_typeof(p_list) = 'array' and jsonb_array_length(p_list) between 1 and 9 then not exists (
    select 1 from jsonb_array_elements(p_list) as t(e)
    where jsonb_typeof(e) <> 'string' or length(e #>> '{}') > 60000 or e #>> '{}' !~* '^\s*<svg[\s>]'
      or regexp_replace(e #>> '{}', 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
        ~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)'
  ) else false end;
$$;

alter table public.blocks add column slides jsonb
  check (slides is null or (svg is not null and public.svgs_ok(slides) and octet_length(slides::text) <= 250000));
-- Copied from the block, which has the check. A film already holds its pictures.
alter table public.commons_pieces add column slides jsonb;
grant select (slides) on public.commons_pieces to anon, authenticated;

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
  elsif new.slides is distinct from old.slides and new.updated_at >= old.updated_at then
    -- Slides are part of what the owner approves, so a tap on Publish from before does not cover new ones.
    new.history := old.history;
    new.revised_at := now();
  else
    new.history := old.history;
    new.revised_at := old.revised_at;
  end if;
  return new;
end;
$$;

-- As before, and a piece that is told in slides for the first time is back at the top of the Feed.
create or replace function public.blocks_surface()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.surfaced_at := new.created_at;
  elsif (new.video is not null and new.video is distinct from old.video and new.clip is null)
    or (new.clip is not null and new.clip is distinct from old.clip)
    or (new.body is distinct from old.body and public.text_change(old.body, new.body) >= 0.15)
    or (new.slides is not null and old.slides is null)
    or ((new.body, new.title, new.caption, new.svg, new.slides, new.image) is distinct from (old.body, old.title, old.caption, old.svg, old.slides, old.image)
      and exists (select 1 from public.block_reactions r where r.user_id = new.user_id and r.block_id = new.id
                  and r.kind = 'note' and not r.deleted and r.created_at > old.updated_at))
  then
    new.surfaced_at := now();
  else
    new.surfaced_at := old.surfaced_at;
  end if;
  return new;
end;
$$;

-- As before, with the slides.
create or replace function public.commons_publish(p_user uuid, p_block text, p_summary text, p_ideas text[])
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
  select * into b from public.blocks x where user_id = p_user and id = p_block and public.block_is_piece(x);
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
    (id, user_id, block_id, author, work_title, kind, title, body, svg, slides, caption, summary, ideas, link, video)
  values (slug, p_user, p_block, writer, w.title, w.kind, coalesce(nullif(btrim(b.title), ''), w.title), b.body, b.svg,
          case when b.video is null then b.slides end, b.caption, btrim(p_summary), p_ideas, b.done_url, b.video)
  on conflict (user_id, block_id) do update set
    work_title = excluded.work_title, kind = excluded.kind, title = excluded.title, body = excluded.body,
    svg = excluded.svg, slides = excluded.slides, caption = excluded.caption, summary = excluded.summary, ideas = excluded.ideas,
    link = excluded.link, video = excluded.video, updated_at = now(),
    status_at = case when p.status = 'live' then p.status_at else now() end, status = 'live'
  returning id into slug;
  -- updated_at stays as it is, so the block does not jump to the top of the Feed again.
  update public.blocks set commons_id = slug where user_id = p_user and id = p_block;
  return slug;
end;
$$;
