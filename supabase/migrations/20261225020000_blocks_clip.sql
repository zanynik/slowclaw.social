-- Voice clips: short pieces of a recording in the owner's own voice (docs/works-agent.md).
--   blocks.clip   which passage to hear: {"journal_id": "...", "quotes": ["..."], "mood": "calm"}
-- Text only. The recording stays on the phone, which finds the words, cuts and renders the clip.

alter table public.blocks add column clip jsonb
  check (clip is null or coalesce(
    jsonb_typeof(clip) = 'object'
    and length(clip ->> 'journal_id') between 1 and 200
    and case when jsonb_typeof(clip -> 'quotes') = 'array' then jsonb_array_length(clip -> 'quotes') between 1 and 8 else false end
    and (clip ->> 'mood') in ('calm', 'warm', 'bright', 'wonder', 'tense', 'none')
    and octet_length(clip::text) <= 16000, false));
