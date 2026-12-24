-- On the live server since 2026-12-24.
-- Pictures of an organization: kept under "o|" and its list ("o|KJ Hatzalah", "o|FD|Dept 60").
-- Who may see or change them goes by the organization. What is said about a picture
-- ("a|pic-<its id>") goes by whose picture it is.
-- Run after 008; safe to run again.
begin;
create or replace function app.key_ok(p_scope text[], p_key text) returns boolean
language sql stable security definer set search_path = app, public as $$
  select p_scope is null or app.cat_ok(p_scope, case
    when left(p_key, 2) = 'a|' then (select o.v->>'cat' from app.overlay o where o.k = p_key and not o.gone)
    when left(p_key, 2) in ('m|','b|','o|') then split_part(p_key, '|', 2) end) $$;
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
    when p_v ? 'pic' then coalesce((select app.key_ok(p_scope, f.entry_key) from app.photos f where f.id = p_v->>'pic'), false)
    else app.cat_ok(p_scope, p_v->>'cat') end $$;
commit;
