-- Picture stories can have painted pictures. A drawing is text and stands in the piece; a painted picture is a file, and its page
-- names it by its SHA-256: <image href="picture:…" width="1080" height="1350"/>. commons_publish_mine takes exactly this and no other image.
-- The files come and go through the function commons-picture. Older versions of the app show such a piece as text.

update storage.buckets set allowed_mime_types = array['video/mp4', 'image/jpeg'] where id = 'slowclaw-works';

-- A drawing without the painted pictures it names, for the checks that forbid every image.
create function public.svg_plain(p_svg text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(p_svg, '<image href="picture:[0-9a-f]{64}" width="1080" height="1350"/>', '', 'g');
$$;

create or replace function public.commons_publish_mine(p_block text, p_kind text, p_title text, p_body text, p_svg text, p_summary text, p_ideas text[], p_slides jsonb default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  writer text;
  was public.commons_pieces;
  slug text;
  film text;
  -- The drawings without the painted pictures they name.
  plain text := public.svg_plain(p_svg);
  plain_slides jsonb := (select jsonb_agg(public.svg_plain(e #>> '{}') order by n) from jsonb_array_elements(p_slides) with ordinality as t(e, n));
  missing boolean;
begin
  if not exists (select 1 from public.sealed_ai_access where user_id = me) then raise exception 'NOT_INVITED'; end if;
  select id into writer from public.commons_authors where user_id = me;
  if writer is null then raise exception 'NAME_MISSING'; end if;
  -- The works agent's own blocks go through commons_publish.
  if p_block !~ '^open:[a-z0-9:-]{1,80}$' then raise exception 'INVALID'; end if;
  if p_kind not in ('document', 'card', 'post', 'video') or length(btrim(coalesce(p_title, ''))) not between 1 and 300
    or length(btrim(coalesce(p_body, ''))) not between 1 and 20000 then raise exception 'INVALID'; end if;
  -- The same check as on blocks.svg.
  if p_svg is not null and (length(p_svg) > 60000 or plain !~* '^\s*<svg[\s>]'
    or regexp_replace(plain, 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
      ~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)')
  then raise exception 'INVALID'; end if;
  if exists (select 1 from unnest(p_ideas) x where x is null or length(btrim(x)) not between 1 and 60) then raise exception 'INVALID'; end if;
  -- Only a card has more pictures. They get the same check as blocks.slides.
  if p_slides is not null and (p_kind <> 'card' or p_svg is null or not public.svgs_ok(plain_slides) or octet_length(p_slides::text) > 250000)
  then raise exception 'INVALID'; end if;
  -- Painted pictures have to be there before the piece is.
  select exists (
    select 1 from regexp_matches(coalesce(p_svg, '') || coalesce(p_slides::text, ''), 'picture:([0-9a-f]{64})', 'g') as m(hash)
    where not exists (select 1 from storage.objects where bucket_id = 'slowclaw-works' and name = me::text || '/pictures/' || m.hash[1] || '.jpg')
  ) into missing;
  if missing then raise exception 'NO_PICTURE'; end if;
  -- A voice clip is the one that this phone has just uploaded.
  if p_kind = 'video' then
    select path into film from public.works_video_tickets
    where user_id = me and open_block = p_block and used_at > now() - interval '1 hour' order by used_at desc limit 1;
    if film is null then raise exception 'NO_CLIP'; end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 1));
  select * into was from public.commons_pieces where user_id = me and block_id = p_block;
  if was.status = 'held' then raise exception 'HELD'; end if;
  if was.id is null and (select count(*) from public.commons_pieces where user_id = me and published_at > now() - interval '1 day') >= 10
  then raise exception 'TOO_MANY'; end if;

  slug := btrim(left(btrim(regexp_replace(lower(p_title), '[^a-z0-9]+', '-', 'g'), '-'), 60), '-');
  slug := case when slug = '' then 'piece' else slug end || '-' || encode(extensions.gen_random_bytes(3), 'hex');
  insert into public.commons_pieces as p (id, user_id, block_id, author, work_title, kind, title, body, svg, slides, summary, ideas, video)
  values (slug, me, p_block, writer, '', p_kind, btrim(p_title), p_body, p_svg, p_slides, btrim(p_summary), p_ideas, film)
  on conflict (user_id, block_id) do update set
    kind = excluded.kind, title = excluded.title, body = excluded.body, svg = excluded.svg, slides = excluded.slides, summary = excluded.summary,
    ideas = excluded.ideas, video = excluded.video, updated_at = now(),
    status_at = case when p.status = 'live' then p.status_at else now() end, status = 'live'
  returning id into slug;
  return slug;
end;
$$;

-- For the function commons-picture. May this account store one more? Counted by day, because most stories have six.
create function public.commons_picture_take(p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.sealed_ai_access where user_id = p_user)
    and not exists (select 1 from public.commons_authors where user_id = p_user and banned)
    and (select count(*) from storage.objects where bucket_id = 'slowclaw-works' and name like p_user::text || '/pictures/%'
         and greatest(created_at, updated_at) > now() - interval '1 day') < 60;
$$;

-- Where a picture of a live piece is. Nothing for a picture that the piece does not show.
create function public.commons_picture(p_piece text, p_hash text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select user_id::text || '/pictures/' || p_hash || '.jpg' from public.commons_pieces
  where id = p_piece and status = 'live' and p_hash ~ '^[0-9a-f]{64}$'
    and (position('picture:' || p_hash in coalesce(svg, '')) > 0 or position('picture:' || p_hash in coalesce(slides::text, '')) > 0);
$$;
revoke all on function public.commons_picture_take(uuid), public.commons_picture(text, text) from public, anon, authenticated;
grant execute on function public.commons_picture_take(uuid), public.commons_picture(text, text) to service_role;
