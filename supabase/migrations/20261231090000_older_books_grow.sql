-- A book of the works agent can go on with pieces made on a phone. The book is in the database, such a piece is not
-- (blocks.id 'open:…'), so commons_gather cannot place it: the phone says which of its published pieces are in the book, and where.
--   p_places   {"open:…": 130, …}, on the same scale as blocks.position and book_position. Empty: none any more.
-- Returns the book's page, or null while it has none. A book that has no page yet, or whose words changed since, needs a fresh
-- pass of commons-check for its title, summary and cover.
create function public.commons_book_places(p_work text, p_places jsonb)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  w public.works;
  c public.commons_collections;
  name text;
begin
  if me is null then raise exception 'NOT_SIGNED_IN'; end if;
  if jsonb_typeof(p_places) is distinct from 'object' or (select count(*) from jsonb_object_keys(p_places)) > 200
    or exists (select 1 from jsonb_each(p_places) e where e.key not like 'open:%' or jsonb_typeof(e.value) <> 'number')
  then raise exception 'INVALID'; end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 1));
  select * into c from public.commons_collections where user_id = me and work_id = p_work;
  select * into w from public.works where user_id = me and id = p_work and not deleted and public.is_collection(kind);
  if not found then p_places := '{}'; end if;

  update public.commons_pieces set collection_id = null, position = 0, work_title = ''
  where user_id = me and collection_id = c.id and block_id like 'open:%' and not p_places ? block_id;
  if not exists (select 1 from public.commons_pieces where user_id = me and p_places ? block_id) then return c.id; end if;

  name := coalesce(nullif(btrim(w.title), ''), 'Untitled');
  if c.id is null or (c.title, c.summary, c.svg) is distinct from (name, w.summary, w.cover) then
    if exists (select 1 from public.commons_authors where user_id = me and banned) then raise exception 'BANNED'; end if;
    if not public.commons_checked(me, array[name, w.summary, w.cover]) then raise exception 'NOT_CHECKED'; end if;
    c.id := public.commons_collection_put(me, w.id, w.kind, name, w.summary, w.cover);
  end if;
  update public.commons_pieces set collection_id = c.id, position = (p_places ->> block_id)::double precision, work_title = w.title
  where user_id = me and p_places ? block_id;
  return c.id;
end;
$$;
revoke all on function public.commons_book_places(text, jsonb) from public, anon;
grant execute on function public.commons_book_places(text, jsonb) to authenticated;
