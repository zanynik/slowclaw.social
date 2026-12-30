-- Discover also looks after a new entry, at most twice a day: 7 daily looks and 14 after entries make 21 searches a week.
-- The Feed also looks back between entries, so a day needs more requests. The sums per person and month stay as they are.
update public.open_ai_settings set weekly_searches = 21, daily_requests = 120 where weekly_searches = 7;
update public.sealed_ai_access set weekly_searches = 21, daily_requests = greatest(daily_requests, 120) where weekly_searches = 7;
update public.sealed_ai_invites set weekly_searches = 21, daily_requests = greatest(daily_requests, 120) where weekly_searches = 7;
