-- The works agent keeps the idea atlas current (docs/works-agent.md, "The ideas").
--   atlas_pages.thinking      where the owner's thinking on an idea stands, written from their entries. Kept
--                             apart from `summary`, which is the owner's own and is never written by the agent.
--   atlas_snippets.read_at    when the agent last read the entry; empty for links only the phone has made.
--                             An entry changed after that is read again.
-- The phone does not send these columns, so its uploads never overwrite them.
--   atlas_link, atlas_think, atlas_idea   the only ways the agent writes the atlas

alter table public.atlas_pages
  add column thinking text not null default '' check (length(thinking) <= 4000),
  add column thinking_at timestamptz;
alter table public.atlas_snippets add column read_at timestamptz;

-- Records which ideas an entry moves. No ideas means: read, and it moves none.
-- A choice the owner made by hand stays, including the choice to link nothing.
create function public.atlas_link(p_user uuid, p_journal text, p_ideas text[], p_type text, p_text text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  j public.journals;
  s public.atlas_snippets;
  ideas text[] := coalesce(p_ideas, '{}');
  nothing boolean := cardinality(ideas) = 0;
begin
  select * into j from public.journals where user_id = p_user and id = p_journal and not deleted;
  if not found then raise exception 'no such entry'; end if;
  if cardinality(ideas) > 4 then raise exception 'an entry moves at most four ideas'; end if;
  if (select count(*) from public.atlas_pages where user_id = p_user and id = any (ideas) and not deleted) <> cardinality(ideas) then
    raise exception 'unknown, deleted or repeated idea';
  end if;
  if not nothing and btrim(coalesce(p_text, '')) = '' then raise exception 'say what the entry did for the idea'; end if;

  select * into s from public.atlas_snippets where user_id = p_user and id = 'snip_' || p_journal for update;
  if s.reflection = 'Linked by hand.' then
    update public.atlas_snippets set read_at = now() where user_id = p_user and id = s.id;
    return 'kept: linked by hand';
  end if;
  insert into public.atlas_snippets as x (user_id, id, journal_id, page_ids, type, text, at, deleted, read_at)
  values (p_user, 'snip_' || p_journal, p_journal, ideas, case when nothing then 'note' else p_type end,
          case when nothing then '' else left(btrim(p_text), 600) end, j.created_at, nothing, now())
  on conflict (user_id, id) do update set
    page_ids = excluded.page_ids, type = excluded.type, text = excluded.text, at = excluded.at,
    deleted = excluded.deleted, read_at = excluded.read_at,
    -- Always newer than what the phone has, so the phone takes it.
    updated_at = greatest(now(), x.updated_at + interval '1 millisecond');
  return case when nothing then 'read: no idea' else 'linked' end;
end;
$$;

-- Rewrites where the thinking on an idea stands. updated_at stays, so an edit waiting on the phone is not lost.
create function public.atlas_think(p_user uuid, p_idea text, p_text text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if btrim(coalesce(p_text, '')) = '' then raise exception 'no text'; end if;
  update public.atlas_pages set thinking = btrim(p_text), thinking_at = now()
  where user_id = p_user and id = p_idea and not deleted;
  if not found then raise exception 'no such idea'; end if;
end;
$$;

-- Adds an idea. An id that was ever used is refused, so an idea the owner deleted does not come back.
create function public.atlas_idea(p_user uuid, p_id text, p_title text, p_domain text, p_parent text, p_kind text, p_summary text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  area text := p_domain;
begin
  if p_id !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then raise exception 'the id is lowercase words with dashes'; end if;
  if btrim(coalesce(p_title, '')) = '' then raise exception 'no title'; end if;
  if exists (select 1 from public.atlas_pages where user_id = p_user and id = p_id) then
    raise exception 'this id is taken, or its idea was deleted by the owner';
  end if;
  if p_parent is not null then
    -- A piece lives in its project's area, and a piece has no pieces of its own.
    select domain_id into area from public.atlas_pages
    where user_id = p_user and id = p_parent and parent_id is null and not deleted;
    if not found then raise exception 'no such project'; end if;
  elsif not exists (select 1 from public.atlas_domains where user_id = p_user and id = area and not deleted) then
    raise exception 'no such area';
  end if;
  insert into public.atlas_pages (user_id, id, domain_id, parent_id, title, kind, summary)
  values (p_user, p_id, area, p_parent, btrim(p_title), coalesce(p_kind, ''), coalesce(btrim(p_summary), ''));
end;
$$;

revoke all on function public.atlas_link(uuid, text, text[], text, text) from public, anon, authenticated, service_role;
revoke all on function public.atlas_think(uuid, text, text) from public, anon, authenticated, service_role;
revoke all on function public.atlas_idea(uuid, text, text, text, text, text, text) from public, anon, authenticated, service_role;
