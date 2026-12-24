-- Lets the works agent fetch a film the owner has published, to put it on zanynik.com.
--   works_film_tickets        one-time permission to fetch one film
-- The agent asks for a ticket with works_film_ticket (SQL, as the database owner) and trades it at
-- the works-video function for a link that works for ten minutes. There is no ticket for a film the
-- owner has not tapped Publish on, or for one made after that tap, which they may not have seen.

create table public.works_film_tickets (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null,
  block_id text not null,
  path text not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '30 minutes',
  used_at timestamptz,
  foreign key (user_id, block_id) references public.blocks (user_id, id) on delete cascade
);
create index works_film_tickets_block on public.works_film_tickets (user_id, block_id);
alter table public.works_film_tickets enable row level security;
revoke all on public.works_film_tickets from anon, authenticated;

-- For the agent: a ticket for the film of one block. Only its hash is kept.
create function public.works_film_ticket(p_user uuid, p_block text)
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
  select video into film from public.blocks
  where user_id = p_user and id = p_block and action = 'publish' and not deleted;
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

-- For the works-video function: spend a ticket and say which film it is for (null when it is spent
-- or expired).
create function public.works_film_take(p_hash text)
returns text
language sql
set search_path = ''
as $$
  update public.works_film_tickets set used_at = now()
  where token_hash = p_hash and used_at is null and expires_at > now()
  returning path;
$$;

revoke all on function public.works_film_ticket(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.works_film_take(text) from public, anon, authenticated;
grant execute on function public.works_film_take(text) to service_role;
grant select, update on public.works_film_tickets to service_role;
