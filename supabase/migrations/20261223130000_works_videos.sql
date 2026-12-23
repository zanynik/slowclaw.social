-- Short films of storyboarded scenes, made by the works agent (docs/works-agent.md).
--   blocks.video              path of the clip in the private bucket slowclaw-works: <user id>/<file>.mp4
--   works_video_tickets       one-time permission to upload one clip for one block
-- The agent has no storage key. It asks for a ticket with works_video_ticket (SQL, as the database
-- owner) and hands the file and the ticket to the works-video function, which stores the clip and
-- only then points the block at it. Only the owner can read their clips.

alter table public.blocks add column video text
  check (video is null or (video ~ '^[0-9a-f-]{36}/[A-Za-z0-9_-]{1,120}\.mp4$' and split_part(video, '/', 1) = user_id::text));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('slowclaw-works', 'slowclaw-works', false, 52428800, array['video/mp4'])
on conflict (id) do nothing;

create policy works_video_read on storage.objects for select to authenticated
  using (bucket_id = 'slowclaw-works' and (storage.foldername(name))[1] = (select auth.uid())::text);

create table public.works_video_tickets (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null,
  block_id text not null,
  path text not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '30 minutes',
  used_at timestamptz,
  foreign key (user_id, block_id) references public.blocks (user_id, id) on delete cascade
);
create index works_video_tickets_block on public.works_video_tickets (user_id, block_id);
alter table public.works_video_tickets enable row level security;
revoke all on public.works_video_tickets from anon, authenticated;

-- For the agent: a ticket for one block. Only its hash is kept.
create function public.works_video_ticket(p_user uuid, p_block text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  token text := encode(extensions.gen_random_bytes(32), 'hex');
  file text := left(regexp_replace(p_block, '[^A-Za-z0-9_-]', '-', 'g'), 100);
begin
  if not exists (select 1 from public.blocks where user_id = p_user and id = p_block and not deleted) then
    raise exception 'no such block';
  end if;
  insert into public.works_video_tickets (token_hash, user_id, block_id, path)
  values (encode(extensions.digest(token, 'sha256'), 'hex'), p_user, p_block,
          p_user::text || '/' || file || '-' || encode(extensions.gen_random_bytes(6), 'hex') || '.mp4');
  return token;
end;
$$;

-- For the works-video function: where a ticket allows a clip to go (null when it is spent or expired).
create function public.works_video_claim(p_hash text)
returns text
language sql
stable
set search_path = ''
as $$
  select path from public.works_video_tickets
  where token_hash = p_hash and used_at is null and expires_at > now();
$$;

-- For the works-video function, once the clip is stored: spend the ticket and show the clip.
create function public.works_video_done(p_hash text)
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
  update public.blocks set video = t.path, stage = 'video', updated_at = now()
  where user_id = t.user_id and id = t.block_id and not deleted;
  return found;
end;
$$;

revoke all on function public.works_video_ticket(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.works_video_claim(text) from public, anon, authenticated;
revoke all on function public.works_video_done(text) from public, anon, authenticated;
grant execute on function public.works_video_claim(text), public.works_video_done(text) to service_role;
grant select, update on public.works_video_tickets to service_role;
