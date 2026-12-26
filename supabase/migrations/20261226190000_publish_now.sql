-- A tap on Publish puts a piece of the works agent into the commons at once, as it does for pieces made on a phone.
-- The app has the exact words read first (commons-check). The words published are the ones in this database, so if the
-- agent changed them meanwhile, the pass does not fit and nothing goes out.
-- The agent still brings pieces that belong on the owner's website there on its next run: done_at stays empty until then.

create function public.commons_publish_now(p_block text, p_summary text, p_ideas text[])
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  b public.blocks;
  w public.works;
  home public.works;
  slug text;
begin
  if me is null or not exists (select 1 from public.sealed_ai_access where user_id = me) then raise exception 'NOT_INVITED'; end if;
  if not exists (select 1 from public.commons_authors where user_id = me) then raise exception 'NAME_MISSING'; end if;
  if length(btrim(coalesce(p_summary, ''))) not between 1 and 600 or coalesce(cardinality(p_ideas), 0) not between 1 and 8
    or exists (select 1 from unnest(p_ideas) x where x is null or length(btrim(x)) not between 1 and 60) then raise exception 'INVALID'; end if;
  -- Locked, so that the agent cannot change it between the check and the copy.
  select * into b from public.blocks x where user_id = me and id = p_block and public.block_is_piece(x) for update;
  if not found then raise exception 'INVALID'; end if;
  select * into w from public.works where user_id = me and id = b.work_id and not deleted;
  if not found then raise exception 'INVALID'; end if;
  if b.clip is not null and b.video is null then raise exception 'NO_CLIP'; end if;
  if exists (select 1 from public.commons_pieces where user_id = me and block_id = p_block and status = 'held') then raise exception 'HELD'; end if;
  -- The same order as in PublishSheet.swift. The slides are one text, one drawing after the other.
  if not public.commons_checked(me, array[coalesce(nullif(btrim(b.title), ''), w.title), b.body, b.svg,
      (select string_agg(e #>> '{}', '' order by n) from jsonb_array_elements(b.slides) with ordinality as t(e, n)), b.caption, p_summary] || p_ideas)
  then raise exception 'NOT_CHECKED'; end if;
  -- Its collection's page shows a title, a description and a cover.
  select * into home from public.works where user_id = me and id = coalesce(b.book_id, b.work_id) and not deleted for share;
  if found and public.is_collection(home.kind) and not public.commons_checked(me, array[home.title, home.summary, home.cover])
  then raise exception 'NOT_CHECKED'; end if;

  insert into public.block_reactions (user_id, id, block_id, work_id, kind, note, created_at, updated_at, deleted)
  values (me, 'react_' || encode(extensions.gen_random_bytes(12), 'hex'), b.id, b.work_id, 'approve', '', now(), now(), false);
  slug := public.commons_publish(me, b.id, p_summary, p_ideas);
  -- Cards, picture stories and posts go nowhere else. The same time as the tap, so the agent has nothing left to do.
  if w.kind in ('card', 'post') then
    update public.blocks set done_at = now() where user_id = me and id = b.id;
  end if;
  return slug;
end;
$$;
revoke all on function public.commons_publish_now(text, text, text[]) from public, anon;
grant execute on function public.commons_publish_now(text, text, text[]) to authenticated;
