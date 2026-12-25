-- Publishing a voice clip (docs/works-agent.md). The clip is made on the owner's phone, so the phone
-- uploads it, and only when the owner taps Publish. Nothing else of the recording is sent.
--   works_clip_ticket   for the owner's app: one upload of the finished clip, for the works-video function

create function public.works_clip_ticket(p_block text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if me is null or not exists (
    select 1 from public.blocks
    where user_id = me and id = p_block and clip is not null and action = 'publish' and not deleted
  ) then raise exception 'This clip cannot be published.'; end if;
  if (select count(*) from public.works_video_tickets
      where user_id = me and block_id = p_block and created_at > now() - interval '1 day') >= 10
  then raise exception 'Too many tries for today. Please try again tomorrow.'; end if;
  return public.works_video_ticket(me, p_block);
end;
$$;
revoke all on function public.works_clip_ticket(text) from public, anon;
grant execute on function public.works_clip_ticket(text) to authenticated;

-- A clip without its film is only a quotation nobody asked to publish.
create function public.commons_clip_needs_film()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.video is null and exists (
    select 1 from public.blocks where user_id = new.user_id and id = new.block_id and clip is not null
  ) then raise exception 'the clip has not been uploaded'; end if;
  return new;
end;
$$;
revoke all on function public.commons_clip_needs_film() from public, anon, authenticated;
create trigger commons_clip_film before insert or update of video on public.commons_pieces
  for each row execute function public.commons_clip_needs_film();
