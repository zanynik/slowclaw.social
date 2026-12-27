-- Picture stories made on a phone can be published, too: commons_publish_mine takes the pictures after the first.
-- Older versions of the app do not name them and work as before.

drop function public.commons_publish_mine(text, text, text, text, text, text, text[]);
create function public.commons_publish_mine(p_block text, p_kind text, p_title text, p_body text, p_svg text, p_summary text, p_ideas text[], p_slides jsonb default null)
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
begin
  if not exists (select 1 from public.sealed_ai_access where user_id = me) then raise exception 'NOT_INVITED'; end if;
  select id into writer from public.commons_authors where user_id = me;
  if writer is null then raise exception 'NAME_MISSING'; end if;
  -- The works agent's own blocks go through commons_publish.
  if p_block !~ '^open:[a-z0-9:-]{1,80}$' then raise exception 'INVALID'; end if;
  if p_kind not in ('document', 'card', 'post', 'video') or length(btrim(coalesce(p_title, ''))) not between 1 and 300
    or length(btrim(coalesce(p_body, ''))) not between 1 and 20000 then raise exception 'INVALID'; end if;
  -- The same check as on blocks.svg.
  if p_svg is not null and (length(p_svg) > 60000 or p_svg !~* '^\s*<svg[\s>]'
    or regexp_replace(p_svg, 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
      ~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)')
  then raise exception 'INVALID'; end if;
  if exists (select 1 from unnest(p_ideas) x where x is null or length(btrim(x)) not between 1 and 60) then raise exception 'INVALID'; end if;
  -- Only a card has more pictures. They get the same check as blocks.slides.
  if p_slides is not null and (p_kind <> 'card' or p_svg is null or not public.svgs_ok(p_slides) or octet_length(p_slides::text) > 250000)
  then raise exception 'INVALID'; end if;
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
revoke all on function public.commons_publish_mine(text, text, text, text, text, text, text[], jsonb) from public, anon;
grant execute on function public.commons_publish_mine(text, text, text, text, text, text, text[], jsonb) to authenticated;

-- The words in every picture must have passed. The slides are one text, one drawing after the other, as in commons_publish_now.
create or replace function public.commons_pieces_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.commons_authors where user_id = new.user_id and banned) then raise exception 'BANNED'; end if;
  -- What the works agent publishes ('open:' is only used by phones) has been read by the agent.
  if new.block_id like 'open:%' and not public.commons_checked(new.user_id, array[new.title, new.body, new.svg]
      || case when new.slides is null then '{}'::text[] else
        array[(select string_agg(e #>> '{}', '' order by n) from jsonb_array_elements(new.slides) with ordinality as t(e, n))] end
      || new.summary || new.ideas)
  then raise exception 'NOT_CHECKED'; end if;
  return new;
end;
$$;
drop trigger commons_pieces_check on public.commons_pieces;
create trigger commons_pieces_check before insert or update of title, body, svg, slides, summary, ideas on public.commons_pieces
  for each row execute function public.commons_pieces_check();
