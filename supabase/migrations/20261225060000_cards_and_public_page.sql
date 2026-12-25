-- Quote cards, and the author's own page in the commons.
--   works.kind 'card'     quote cards: a short message on a picture (docs/works-agent.md)
--   commons_my_page       the address of the reader's own author page, for "My public page" in Projects
--   commons_withdraw      a piece that was only in the commons becomes a draft again when it is taken out

alter table public.works drop constraint works_kind_check;
alter table public.works add constraint works_kind_check
  check (kind in ('script', 'book', 'essay', 'document', 'email', 'post', 'card', 'video', 'game'));

-- Null until something of theirs is live, because the page does not exist before that.
create function public.commons_my_page()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select a.id from public.commons_authors a
  where a.user_id = (select auth.uid())
    and exists (select 1 from public.commons_pieces p where p.author = a.id and p.status = 'live');
$$;
revoke all on function public.commons_my_page() from public, anon;
grant execute on function public.commons_my_page() to authenticated;

create or replace function public.commons_withdraw(p_piece text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  gone text[];
begin
  update public.commons_pieces set status = 'withdrawn', status_at = now(), updated_at = now()
  where id = p_piece and user_id = me and status <> 'withdrawn';
  if not found then return false; end if;
  -- Published nowhere else: a draft again. The old tap goes too, so only a new one can publish it.
  with drafts as (
    update public.blocks set commons_id = null, done_at = null
    where user_id = me and commons_id = p_piece and done_url is null
    returning id
  ) select array_agg(id) into gone from drafts;
  update public.block_reactions set deleted = true, updated_at = greatest(now(), updated_at)
  where user_id = me and block_id = any (gone) and kind = 'approve' and not deleted;
  update public.blocks set commons_id = null where user_id = me and commons_id = p_piece;
  return true;
end;
$$;
