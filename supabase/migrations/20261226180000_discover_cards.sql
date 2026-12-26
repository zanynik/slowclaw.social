-- Discover cards that work like the Feed's (docs/discovery-agent.md, A find), and journals that answer one.
--   finds.hook       one line that makes someone want to know more; the title stays as published
--   finds.svg        the card's picture, or the first of its slides; the same rule as blocks.svg
--   finds.slides     the pictures after it: the main points of a long read
--   finds.starts_at  for a video: the second where the part that matters for the idea begins
--   finds.surprise   one a day from outside the owner's usual subjects; it needs no idea
--   journals.about   what the entry answers: {find_id, title, url, source, gist, question}. These are the source's
--                    words, never the owner's. A copy, so that the entry keeps its context without the find.
alter table public.finds
  add column hook text not null default '' check (length(hook) <= 200),
  add column svg text check (svg is null or public.svgs_ok(jsonb_build_array(svg))),
  add column slides jsonb check (slides is null or (svg is not null and public.svgs_ok(slides) and octet_length(slides::text) <= 250000)),
  add column starts_at integer check (starts_at is null or starts_at between 0 and 86400),
  add column surprise boolean not null default false;

alter table public.finds drop constraint finds_page_ids_check;
alter table public.finds add constraint finds_page_ids_check check (cardinality(page_ids) <= 5 and (surprise or cardinality(page_ids) >= 1));

alter table public.journals add column about jsonb
  check (about is null or (jsonb_typeof(about) = 'object' and octet_length(about::text) <= 16000));
