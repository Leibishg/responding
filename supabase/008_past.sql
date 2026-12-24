-- On the live server since 2026-12-24.
-- Past members are records {past: the list they were on, unit, name}, without a cat, and the places
-- where an organization's vehicles are housed are {spots: the list, names}. Someone who sees only
-- some organizations sees those of his, and no others.
-- Run after 007; safe to run again.
begin;
create or replace function app.row_ok(p_scope text[], p_k text, p_v jsonb) returns boolean
language sql stable security definer set search_path = app, public as $$
  select case
    when p_scope is null then true
    when left(p_k, 2) <> 'a|' then app.key_ok(p_scope, substr(p_k, 3))
    when jsonb_typeof(p_v) is distinct from 'object' then false
    when p_v ? 'same' then app.key_ok(p_scope, p_v->'same'->>0) and app.key_ok(p_scope, p_v->'same'->>1)
    when p_v ? 'box' then app.cat_ok(p_scope, p_v->>'box')
    when p_v ? 'past' then app.cat_ok(p_scope, split_part(p_v->>'past', '|', 1))
    when p_v ? 'spots' then app.cat_ok(p_scope, split_part(p_v->>'spots', '|', 1))
    else app.cat_ok(p_scope, p_v->>'cat') end $$;
commit;
