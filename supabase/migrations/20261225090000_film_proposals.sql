-- Films are made only when the owner asks. The works agent puts an idea for a short clip in the Feed (a block with
-- stage 'video', no film and no voice clip); the owner's tap on "Make a short clip" is a 'film' reaction.
-- App versions before 0.17 do not know this kind and skip it.

alter table public.block_reactions drop constraint block_reactions_kind_check;
alter table public.block_reactions add constraint block_reactions_kind_check
  check (kind in ('up', 'down', 'note', 'approve', 'film'));
