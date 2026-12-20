-- A cover drawing for each work, shown as its thumbnail in the Feed, with the same
-- safety check as blocks.svg (no scripts, no links, nothing loaded from the network).
alter table public.works add column cover text
  check (cover is null or (
    length(cover) <= 30000
    and cover ~* '^\s*<svg[\s>]'
    and regexp_replace(cover, 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
        !~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)'
  ));

-- The Claude session a run happened in, so the owner can open it from the app.
alter table public.works_agent_runs add column session_url text
  check (session_url is null or session_url ~ '^https://claude\.ai/code/session_[A-Za-z0-9]{8,64}$');
