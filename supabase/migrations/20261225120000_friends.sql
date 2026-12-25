-- SlowClaw for friends: their journals, ideas and pieces stay on their phones. Here is only what cannot be
-- on a phone: who may use the sealed AI and how much, and the pieces they tap Publish on.

-- 1. Invites. Accounts are free to make, so a code opens the sealed AI. Codes are never in the app or the repository.
create table public.sealed_ai_invites (
  code text primary key check (code ~ '^[A-Z0-9]{8,32}$'),
  seats integer not null check (seats between 1 and 1000),
  used integer not null default 0,
  daily_requests integer not null default 40 check (daily_requests between 0 and 1000),
  weekly_searches integer not null default 3 check (weekly_searches between 0 and 100),
  monthly_usd numeric(8, 2) not null default 5 check (monthly_usd >= 0),
  created_at timestamptz not null default now(),
  check (used <= seats)
);
alter table public.sealed_ai_invites enable row level security;
revoke all on public.sealed_ai_invites from public, anon, authenticated;

-- 2. Limits: a search of the web costs far more than the rest, so it has its own, and nobody passes a sum per month.
alter table public.sealed_ai_access
  add column weekly_searches integer not null default 3 check (weekly_searches between 0 and 100),
  add column monthly_usd numeric(8, 2) not null default 5 check (monthly_usd >= 0);
alter table public.sealed_ai_usage add column searches integer not null default 0;

-- True when the code gives access, or the account already has it.
create function public.sealed_ai_join(p_code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  invite public.sealed_ai_invites;
begin
  if me is null then return false; end if;
  -- One at a time per account, so that two taps cannot take two seats.
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  if exists (select 1 from public.sealed_ai_access where user_id = me) then return true; end if;
  update public.sealed_ai_invites set used = used + 1
  where code = regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g') and used < seats
  returning * into invite;
  if not found then return false; end if;
  insert into public.sealed_ai_access (user_id, daily_requests, weekly_searches, monthly_usd)
  values (me, invite.daily_requests, invite.weekly_searches, invite.monthly_usd);
  return true;
end;
$$;

-- Counts one request before it is sent. False: no access, or a limit is reached.
drop function public.sealed_ai_take(uuid);
create function public.sealed_ai_take(p_user uuid, p_search boolean default false)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  a public.sealed_ai_access;
  today date := (now() at time zone 'utc')::date;
begin
  select * into a from public.sealed_ai_access where user_id = p_user;
  if not found or a.daily_requests < 1 then return false; end if;
  if (select coalesce(sum(cost_usd), 0) from public.sealed_ai_usage
      where user_id = p_user and day >= date_trunc('month', today)::date) >= a.monthly_usd then return false; end if;
  if p_search and (select coalesce(sum(searches), 0) from public.sealed_ai_usage
                   where user_id = p_user and day > today - 7) >= a.weekly_searches then return false; end if;
  insert into public.sealed_ai_usage as u (user_id, requests, searches) values (p_user, 1, p_search::integer)
  on conflict (user_id, day) do update set requests = u.requests + 1, searches = u.searches + excluded.searches
  where u.requests < a.daily_requests;
  return found;
end;
$$;

-- What a request cost. p_search: it searched the web without saying so, which still counts.
drop function public.sealed_ai_record(uuid, bigint, bigint, numeric);
create function public.sealed_ai_record(p_user uuid, p_prompt bigint, p_completion bigint, p_cost numeric, p_search boolean default false)
returns void
language sql
set search_path = ''
as $$
  update public.sealed_ai_usage
  set prompt_tokens = prompt_tokens + greatest(0, p_prompt),
      completion_tokens = completion_tokens + greatest(0, p_completion),
      cost_usd = cost_usd + greatest(0, p_cost),
      searches = searches + p_search::integer
  where user_id = p_user and day = (now() at time zone 'utc')::date;
$$;

-- 3. Publishing from the phone. The works agent publishes only for the account it works for; a friend's phone does it
-- itself, with nothing but the piece. Invited accounts only, because the commons is public.
create function public.commons_set_name(p_name text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  clean text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  slug text;
begin
  if not exists (select 1 from public.sealed_ai_access where user_id = me) then raise exception 'NOT_INVITED'; end if;
  if length(clean) not between 2 and 60 or clean ~ '[<>[:cntrl:]]' then raise exception 'NAME_INVALID'; end if;
  update public.commons_authors set name = clean where user_id = me returning id into slug;
  if found then return slug; end if;
  slug := btrim(left(btrim(regexp_replace(lower(clean), '[^a-z0-9]+', '-', 'g'), '-'), 30), '-');
  if length(slug) < 3 then slug := 'writer-' || encode(extensions.gen_random_bytes(3), 'hex'); end if;
  if exists (select 1 from public.commons_authors where id = slug) then
    slug := slug || '-' || encode(extensions.gen_random_bytes(3), 'hex');
  end if;
  insert into public.commons_authors (user_id, id, name) values (me, slug, clean);
  return slug;
end;
$$;

create function public.commons_publish_mine(p_block text, p_kind text, p_title text, p_body text, p_svg text, p_summary text, p_ideas text[])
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
begin
  if not exists (select 1 from public.sealed_ai_access where user_id = me) then raise exception 'NOT_INVITED'; end if;
  select id into writer from public.commons_authors where user_id = me;
  if writer is null then raise exception 'NAME_MISSING'; end if;
  -- The works agent's own blocks go through commons_publish.
  if p_block !~ '^open:[a-z0-9:-]{1,80}$' then raise exception 'INVALID'; end if;
  if p_kind not in ('document', 'card', 'post') or length(btrim(coalesce(p_title, ''))) not between 1 and 300
    or length(btrim(coalesce(p_body, ''))) not between 1 and 20000 then raise exception 'INVALID'; end if;
  -- The same check as on blocks.svg.
  if p_svg is not null and (length(p_svg) > 60000 or p_svg !~* '^\s*<svg[\s>]'
    or regexp_replace(p_svg, 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
      ~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)')
  then raise exception 'INVALID'; end if;
  if exists (select 1 from unnest(p_ideas) x where x is null or length(btrim(x)) not between 1 and 60) then raise exception 'INVALID'; end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 1));
  select * into was from public.commons_pieces where user_id = me and block_id = p_block;
  if was.status = 'held' then raise exception 'HELD'; end if;
  if was.id is null and (select count(*) from public.commons_pieces where user_id = me and published_at > now() - interval '1 day') >= 10
  then raise exception 'TOO_MANY'; end if;

  slug := btrim(left(btrim(regexp_replace(lower(p_title), '[^a-z0-9]+', '-', 'g'), '-'), 60), '-');
  slug := case when slug = '' then 'piece' else slug end || '-' || encode(extensions.gen_random_bytes(3), 'hex');
  insert into public.commons_pieces as p (id, user_id, block_id, author, work_title, kind, title, body, svg, summary, ideas)
  values (slug, me, p_block, writer, '', p_kind, btrim(p_title), p_body, p_svg, btrim(p_summary), p_ideas)
  on conflict (user_id, block_id) do update set
    kind = excluded.kind, title = excluded.title, body = excluded.body, svg = excluded.svg, summary = excluded.summary,
    ideas = excluded.ideas, updated_at = now(),
    status_at = case when p.status = 'live' then p.status_at else now() end, status = 'live'
  returning id into slug;
  return slug;
end;
$$;

revoke all on function public.sealed_ai_join(text), public.commons_set_name(text),
  public.commons_publish_mine(text, text, text, text, text, text, text[]) from public, anon;
grant execute on function public.sealed_ai_join(text), public.commons_set_name(text),
  public.commons_publish_mine(text, text, text, text, text, text, text[]) to authenticated;
revoke all on function public.sealed_ai_take(uuid, boolean) from public, anon, authenticated;
revoke all on function public.sealed_ai_record(uuid, bigint, bigint, numeric, boolean) from public, anon, authenticated;
grant execute on function public.sealed_ai_take(uuid, boolean) to service_role;
grant execute on function public.sealed_ai_record(uuid, bigint, bigint, numeric, boolean) to service_role;
