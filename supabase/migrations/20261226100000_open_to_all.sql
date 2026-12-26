-- SlowClaw for everyone: the Feed needs no invite code, one sum per month protects the person who pays, and nothing a
-- phone publishes goes public before it was checked.

-- 1. The limits, in one row that the person who runs SlowClaw can edit in the dashboard.
create table public.open_ai_settings (
  only_row boolean primary key default true check (only_row),
  -- What everyone together may cost in a month, and at most a tenth of it on one day, so that one bad day cannot use it up.
  monthly_total_usd numeric(8, 2) not null default 50 check (monthly_total_usd >= 0),
  -- Off: new people need a code again. Who is in stays in.
  open_to_all boolean not null default true,
  daily_requests integer not null default 40 check (daily_requests between 0 and 1000),
  weekly_searches integer not null default 3 check (weekly_searches between 0 and 100),
  monthly_usd numeric(8, 2) not null default 3 check (monthly_usd >= 0),
  -- Accounts are free to make, so a script could collect them.
  joins_a_day integer not null default 300 check (joins_a_day >= 0),
  joins_per_address integer not null default 5 check (joins_per_address >= 0),
  secret text not null default encode(extensions.gen_random_bytes(32), 'hex')
);
insert into public.open_ai_settings default values;
alter table public.open_ai_settings enable row level security;
revoke all on public.open_ai_settings from public, anon, authenticated, service_role;

-- New accounts per network address: only a scrambled form of it, and only for the running day.
create table public.sealed_ai_joins (
  day date not null default (now() at time zone 'utc')::date,
  address text not null,
  accounts integer not null default 1,
  primary key (day, address)
);
alter table public.sealed_ai_joins enable row level security;
revoke all on public.sealed_ai_joins from public, anon, authenticated, service_role;

-- 2. Access without a code. People with a code are not stopped by the total, only by their own limits.
alter table public.sealed_ai_access add column invited boolean not null default true;
create index sealed_ai_usage_day on public.sealed_ai_usage (day);
alter table public.sealed_ai_usage add column checks integer not null default 0;

create or replace function public.sealed_ai_join(p_code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  code_given text := regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
  had public.sealed_ai_access;
  invite public.sealed_ai_invites;
  s public.open_ai_settings;
  today date := (now() at time zone 'utc')::date;
  h json := nullif(current_setting('request.headers', true), '')::json;
  raw text := btrim(coalesce(h ->> 'cf-connecting-ip', split_part(h ->> 'x-forwarded-for', ',', 1), ''));
  at_address text;
begin
  if me is null then return false; end if;
  -- One at a time per account, so that two taps cannot take two seats.
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  select * into had from public.sealed_ai_access where user_id = me;

  if code_given <> '' and not coalesce(had.invited, false) then
    update public.sealed_ai_invites set used = used + 1 where code = code_given and used < seats returning * into invite;
    if not found then return false; end if;
    insert into public.sealed_ai_access (user_id, daily_requests, weekly_searches, monthly_usd, invited)
    values (me, invite.daily_requests, invite.weekly_searches, invite.monthly_usd, true)
    on conflict (user_id) do update set daily_requests = excluded.daily_requests, weekly_searches = excluded.weekly_searches,
      monthly_usd = excluded.monthly_usd, invited = true;
    return true;
  end if;
  if had.user_id is not null then return true; end if;

  select * into s from public.open_ai_settings;
  if not s.open_to_all then return false; end if;
  perform pg_advisory_xact_lock(hashtextextended('sealed_ai_join', 0));
  delete from public.sealed_ai_joins where day < today;
  if (select coalesce(sum(accounts), 0) from public.sealed_ai_joins) >= s.joins_a_day then raise exception 'TOO_MANY_TODAY'; end if;
  begin
    -- A home has one IPv4 address, but a whole /64 of IPv6 ones.
    at_address := case when family(raw::inet) = 6 then host(network(set_masklen(raw::inet, 64))) else host(raw::inet) end;
  exception when others then at_address := 'unknown';
  end;
  at_address := encode(extensions.hmac(today::text || at_address, s.secret, 'sha256'), 'hex');
  if coalesce((select accounts from public.sealed_ai_joins where day = today and address = at_address), 0) >= s.joins_per_address
  then raise exception 'TOO_MANY_TODAY'; end if;
  insert into public.sealed_ai_joins as j (day, address) values (today, at_address)
  on conflict (day, address) do update set accounts = j.accounts + 1;
  insert into public.sealed_ai_access (user_id, daily_requests, weekly_searches, monthly_usd, invited)
  values (me, s.daily_requests, s.weekly_searches, s.monthly_usd, false);
  return true;
end;
$$;

-- True when everyone together has used the sum of the month, or today's part of it.
create function public.open_ai_spent()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(u.cost_usd), 0) >= s.monthly_total_usd
    or coalesce(sum(u.cost_usd) filter (where u.day = (now() at time zone 'utc')::date), 0) >= s.monthly_total_usd / 10
  from public.open_ai_settings s
  left join public.sealed_ai_usage u on u.day >= date_trunc('month', now() at time zone 'utc')::date
  group by s.monthly_total_usd;
$$;

-- Counts one request before it is sent. False: no access, or a limit is reached.
create or replace function public.sealed_ai_take(p_user uuid, p_search boolean default false)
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
  if not a.invited and public.open_ai_spent() then return false; end if;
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

-- Why a request was refused, for the words the app shows.
create function public.sealed_ai_why(p_user uuid)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when not exists (select 1 from public.sealed_ai_access where user_id = p_user) then 'NO_ACCESS'
    when exists (select 1 from public.sealed_ai_access where user_id = p_user and not invited) and public.open_ai_spent() then 'TOTAL_REACHED'
    else 'LIMIT_REACHED' end;
$$;

-- 3. Publishing. The function commons-check reads the exact words first and leaves a pass for them here; without a fresh
-- pass nothing from a phone becomes public. Only a fingerprint of the words is kept.
create table public.commons_checks (
  user_id uuid not null references auth.users(id) on delete cascade,
  fingerprint text not null,
  passed_at timestamptz not null default now(),
  primary key (user_id, fingerprint)
);
alter table public.commons_checks enable row level security;
revoke all on public.commons_checks from public, anon, authenticated, service_role;

-- The words that belong together, in a fixed order. Spaces around them do not count.
create function public.commons_fingerprint(p_texts text[])
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest(array(select btrim(coalesce(x, ''), E' \t\r\n') from unnest(p_texts) with ordinality as t(x, n) order by n)::text, 'sha256'), 'hex');
$$;

-- May this account ask for one more check today? A check costs next to nothing, so the total does not stop it.
create function public.commons_check_take(p_user uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  today date := (now() at time zone 'utc')::date;
begin
  if not exists (select 1 from public.sealed_ai_access where user_id = p_user) then return 'NOT_INVITED'; end if;
  if exists (select 1 from public.commons_authors where user_id = p_user and banned) then return 'BANNED'; end if;
  if (select coalesce(sum(checks), 0) from public.sealed_ai_usage where day = today) >= 3000 then return 'TOO_MANY'; end if;
  insert into public.sealed_ai_usage as u (user_id, checks) values (p_user, 1)
  on conflict (user_id, day) do update set checks = u.checks + 1 where u.checks < 30;
  return case when found then 'OK' else 'TOO_MANY' end;
end;
$$;

create function public.commons_check_pass(p_user uuid, p_texts text[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.commons_checks where user_id = p_user and passed_at < now() - interval '1 day';
  insert into public.commons_checks (user_id, fingerprint) values (p_user, public.commons_fingerprint(p_texts))
  on conflict (user_id, fingerprint) do update set passed_at = now();
end;
$$;

-- True when exactly these words passed within the last hour.
create function public.commons_checked(p_user uuid, p_texts text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.commons_checks
    where user_id = p_user and fingerprint = public.commons_fingerprint(p_texts) and passed_at > now() - interval '1 hour');
$$;

-- Someone who keeps breaking the rules loses their place.
alter table public.commons_authors add column banned boolean not null default false;

-- Triggers, so that no way of publishing from a phone can go around it.
create function public.commons_pieces_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.commons_authors where user_id = new.user_id and banned) then raise exception 'BANNED'; end if;
  -- What the works agent publishes ('open:' is only used by phones) has been read by the agent.
  if new.block_id like 'open:%' and not public.commons_checked(new.user_id, array[new.title, new.body, new.svg, new.summary] || new.ideas)
  then raise exception 'NOT_CHECKED'; end if;
  return new;
end;
$$;
create trigger commons_pieces_check before insert or update of title, body, svg, summary, ideas on public.commons_pieces
  for each row execute function public.commons_pieces_check();

create function public.commons_authors_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Without a signed-in person it is the one who runs SlowClaw.
  if (select auth.uid()) is null then return new; end if;
  if tg_op = 'UPDATE' and new.name = old.name then return new; end if;
  if new.banned then raise exception 'BANNED'; end if;
  if not public.commons_checked(new.user_id, array[new.name]) then raise exception 'NOT_CHECKED'; end if;
  return new;
end;
$$;
create trigger commons_authors_check before insert or update of name on public.commons_authors
  for each row execute function public.commons_authors_check();

-- The same for a book that exists only on a phone: its title, summary and cover are public, too.
create function public.commons_collections_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.work_id not like 'open:%' then return new; end if;
  if exists (select 1 from public.commons_authors where user_id = new.user_id and banned) then raise exception 'BANNED'; end if;
  if tg_op = 'UPDATE' and (new.title, new.summary, new.svg) is not distinct from (old.title, old.summary, old.svg) then return new; end if;
  if not public.commons_checked(new.user_id, array[new.title, new.summary, new.svg]) then raise exception 'NOT_CHECKED'; end if;
  return new;
end;
$$;
create trigger commons_collections_check before insert or update of title, summary, svg on public.commons_collections
  for each row execute function public.commons_collections_check();

-- For the person who runs SlowClaw: takes all pieces of an author down and stops new ones.
create function public.commons_ban(p_author text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  update public.commons_authors set banned = true where id = p_author;
  if not found then raise exception 'no such author'; end if;
  update public.commons_pieces set status = 'held', status_at = now(), updated_at = now() where author = p_author and status = 'live';
  update public.commons_reports set reviewed_at = now()
  where reviewed_at is null and piece_id in (select id from public.commons_pieces where author = p_author);
end;
$$;

revoke all on function public.open_ai_spent(), public.sealed_ai_why(uuid), public.commons_fingerprint(text[]),
  public.commons_check_take(uuid), public.commons_check_pass(uuid, text[]), public.commons_checked(uuid, text[]),
  public.commons_pieces_check(), public.commons_authors_check(), public.commons_collections_check(), public.commons_ban(text)
  from public, anon, authenticated, service_role;
grant execute on function public.open_ai_spent(), public.sealed_ai_why(uuid), public.commons_check_take(uuid),
  public.commons_check_pass(uuid, text[]) to service_role;
