-- Every finished piece in the Feed can be published, not only those the agent marked with action = 'publish'.
-- What decides is the owner's tap, which these functions already ask for. An idea for a clip is not a piece yet.
-- And a voice clip that an open model picked on the phone can be published like the other pieces made there.

create function public.block_is_piece(b public.blocks)
returns boolean
language sql
immutable
set search_path = ''
as $$ select not b.deleted and not (b.stage = 'video' and b.video is null and b.clip is null); $$;
revoke all on function public.block_is_piece(public.blocks) from public, anon, authenticated;

create or replace function public.works_film_ticket(p_user uuid, p_block text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  token text := encode(extensions.gen_random_bytes(32), 'hex');
  film text;
  made timestamptz;
  approved timestamptz;
begin
  select video into film from public.blocks b
  where user_id = p_user and id = p_block and public.block_is_piece(b);
  if film is null then raise exception 'no film to publish'; end if;
  select max(updated_at) into approved from public.block_reactions
  where user_id = p_user and block_id = p_block and kind = 'approve' and not deleted;
  if approved is null then raise exception 'not approved'; end if;
  select max(used_at) into made from public.works_video_tickets where user_id = p_user and path = film;
  if made is null or approved < made then raise exception 'film is newer than the approval'; end if;
  insert into public.works_film_tickets (token_hash, user_id, block_id, path)
  values (encode(extensions.digest(token, 'sha256'), 'hex'), p_user, p_block, film);
  return token;
end;
$$;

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

-- A ticket is for a block, or for a clip that exists only on the phone (its id starts with "open:").
alter table public.works_video_tickets alter column block_id drop not null;
alter table public.works_video_tickets add column open_block text check (open_block ~ '^open:[a-z0-9:-]{1,80}$');
alter table public.works_video_tickets add constraint works_video_tickets_one check (num_nonnulls(block_id, open_block) = 1);
-- The key to blocks does not reach these, so they go with the account itself.
alter table public.works_video_tickets add constraint works_video_tickets_user
  foreign key (user_id) references auth.users (id) on delete cascade;
create index works_video_tickets_open on public.works_video_tickets (user_id, open_block) where open_block is not null;

create or replace function public.works_clip_ticket(p_block text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  token text;
begin
  if me is null then raise exception 'This clip cannot be published.'; end if;
  if p_block like 'open:%' then
    if p_block !~ '^open:[a-z0-9:-]{1,80}$' or not exists (select 1 from public.sealed_ai_access where user_id = me)
    then raise exception 'This clip cannot be published.'; end if;
    -- One at a time per account, so that the count holds.
    perform pg_advisory_xact_lock(hashtextextended(me::text, 2));
    -- Not per clip, because the server cannot see which clips a phone has.
    if (select count(*) from public.works_video_tickets
        where user_id = me and open_block is not null and created_at > now() - interval '1 day') >= 10
    then raise exception 'Too many tries for today. Please try again tomorrow.'; end if;
    token := encode(extensions.gen_random_bytes(32), 'hex');
    insert into public.works_video_tickets (token_hash, user_id, open_block, path)
    values (encode(extensions.digest(token, 'sha256'), 'hex'), me, p_block,
            me::text || '/' || replace(p_block, ':', '-') || '-' || encode(extensions.gen_random_bytes(6), 'hex') || '.mp4');
    return token;
  end if;
  if not exists (
    select 1 from public.blocks b
    where user_id = me and id = p_block and clip is not null and public.block_is_piece(b)
  ) then raise exception 'This clip cannot be published.'; end if;
  if (select count(*) from public.works_video_tickets
      where user_id = me and block_id = p_block and created_at > now() - interval '1 day') >= 10
  then raise exception 'Too many tries for today. Please try again tomorrow.'; end if;
  return public.works_video_ticket(me, p_block);
end;
$$;

create or replace function public.works_video_done(p_hash text)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  t public.works_video_tickets;
begin
  update public.works_video_tickets set used_at = now()
  where token_hash = p_hash and used_at is null returning * into t;
  if not found then return false; end if;
  -- A clip that exists only on the phone has no block here; commons_publish_mine finds it by its ticket.
  if t.open_block is not null then return true; end if;
  update public.blocks set video = t.path, stage = 'video', updated_at = now()
  where user_id = t.user_id and id = t.block_id and not deleted;
  return found;
end;
$$;

create or replace function public.commons_publish_mine(p_block text, p_kind text, p_title text, p_body text, p_svg text, p_summary text, p_ideas text[])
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
  insert into public.commons_pieces as p (id, user_id, block_id, author, work_title, kind, title, body, svg, summary, ideas, video)
  values (slug, me, p_block, writer, '', p_kind, btrim(p_title), p_body, p_svg, btrim(p_summary), p_ideas, film)
  on conflict (user_id, block_id) do update set
    kind = excluded.kind, title = excluded.title, body = excluded.body, svg = excluded.svg, summary = excluded.summary,
    ideas = excluded.ideas, video = excluded.video, updated_at = now(),
    status_at = case when p.status = 'live' then p.status_at else now() end, status = 'live'
  returning id into slug;
  return slug;
end;
$$;

-- When a piece last deserved a place at the top of the Feed: when it was made, when its film arrived, when its text
-- was really rewritten, or when a comment was answered. A new picture, a typo or a tap on Publish does not count.
-- The trigger keeps it; nobody writes it.
alter table public.blocks add column surfaced_at timestamptz;

-- How much two texts differ by their words: 0 is the same, 1 is nothing in common.
create function public.text_change(a text, b text)
returns numeric
language sql
immutable
set search_path = ''
as $$
  with x as (select w, count(*) n from regexp_split_to_table(lower(coalesce(a, '')), '[[:space:][:punct:]]+') w where w <> '' group by w),
       y as (select w, count(*) n from regexp_split_to_table(lower(coalesce(b, '')), '[[:space:][:punct:]]+') w where w <> '' group by w)
  select 1 - coalesce(2.0 * (select sum(least(x.n, y.n)) from x join y using (w))
    / nullif((select coalesce(sum(n), 0) from x) + (select coalesce(sum(n), 0) from y), 0), case when a is not distinct from b then 1 else 0 end);
$$;

create function public.blocks_surface()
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
    or ((new.body, new.title, new.caption, new.svg, new.image) is distinct from (old.body, old.title, old.caption, old.svg, old.image)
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
revoke all on function public.text_change(text, text), public.blocks_surface() from public, anon, authenticated;

-- The same for the blocks that are there. updated_at stays, so nothing jumps.
update public.blocks b set surfaced_at = greatest(b.created_at,
  (select max(v.at) from (
     select at, body, lag(at) over (order by n) as before, lag(body) over (order by n) as was
     from (select (e ->> 'at')::timestamptz as at, e ->> 'body' as body, n
           from jsonb_array_elements(b.history || jsonb_build_array(jsonb_build_object('at', b.revised_at, 'body', b.body))) with ordinality as t(e, n)) x
   ) v where v.before is not null and (public.text_change(v.was, v.body) >= 0.15 or exists (
     select 1 from public.block_reactions r where r.user_id = b.user_id and r.block_id = b.id and r.kind = 'note' and not r.deleted
       and r.created_at > v.before and r.created_at < v.at))),
  case when b.clip is null then (select max(t.used_at) from public.works_video_tickets t where t.user_id = b.user_id and t.block_id = b.id) end);
alter table public.blocks alter column surfaced_at set not null;
create trigger blocks_surface before insert or update on public.blocks
  for each row execute function public.blocks_surface();
