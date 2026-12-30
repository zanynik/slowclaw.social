-- Discover may search the web once a day for everybody, not three times a week.
update public.open_ai_settings set weekly_searches = 7 where weekly_searches = 3;
update public.sealed_ai_access set weekly_searches = 7 where weekly_searches = 3;
update public.sealed_ai_invites set weekly_searches = 7 where weekly_searches = 3;
