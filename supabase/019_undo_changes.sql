-- "Undo changes" (More, and at the end of someone's Edit page): what was changed in the app, the newest first, and
-- what it was before, so that the app can put it back days later too, with the pictures.
-- app.overlay_was (011) keeps what a line was. From now on a new line leaves a row there too: before it there was
-- nothing. app.photos_was is the same for the pictures, without the pictures themselves: whose each one was. Its
-- first row, without an id, says from when on all of it is there.
-- r_changes: {rows, more, next: where the older ones begin, since: from when on they are kept}. A row is [when (in
-- microseconds, everything of one save has the same), who (null: he himself), k, before, after], null is "not there".
-- A picture is k "f|<its id>", with whose it was and is, and then its type, when it was made, and whether it can still
-- be put back. p_ask: {before: only what is older than that, keys: only what is about these lines, words: or has this
-- in a number or a name}. A save always comes whole. A founder sees everybody's changes, who may change things sees
-- his own.
-- r_photo_get: whoever took a picture out can put it back himself.
-- key_ok: what belongs to a past member goes by the organization he was in.
-- Run after 018; safe to run again. On the live server since 2026-12-30.
begin;
create or replace function app.keep_was() returns trigger
language plpgsql security definer set search_path = app, public as $$
begin
  begin
    if tg_op = 'DELETE' then
      insert into app.overlay_was(k, v, gone, rev, at, by_user) values (old.k, old.v, old.gone, old.rev, old.updated_at, old.updated_by);
    elsif tg_op = 'INSERT' then
      if not new.gone then insert into app.overlay_was(k, v, gone, rev, next_user) values (new.k, null, true, 0, new.updated_by); end if;
    elsif old.v is distinct from new.v or old.gone is distinct from new.gone then
      insert into app.overlay_was(k, v, gone, rev, at, by_user, next_user) values (old.k, old.v, old.gone, old.rev, old.updated_at, old.updated_by, new.updated_by);
    end if;
    if random() < 0.01 then delete from app.overlay_was where until < now() - interval '90 days'; end if;
  exception when others then null; -- it is never in the way of what somebody saves
  end;
  return null;
end $$;
revoke all on function app.keep_was() from public, anon, authenticated;
drop trigger if exists keep_was on app.overlay;
create trigger keep_was after insert or update or delete on app.overlay for each row execute function app.keep_was();
create index if not exists overlay_was_until on app.overlay_was(until);

create table if not exists app.photos_was(
  n bigint generated always as identity primary key,
  id text not null, entry_key text, -- null: it was not there
  until timestamptz not null default now(), next_user uuid -- when that was changed, and by whom
);
create index if not exists photos_was_id on app.photos_was(id, n);
create index if not exists photos_was_until on app.photos_was(until);
alter table app.photos_was enable row level security;
revoke all on app.photos_was from public, anon, authenticated;
insert into app.photos_was(id) select '' where not exists (select 1 from app.photos_was);

create or replace function app.keep_whose() returns trigger
language plpgsql security definer set search_path = app, public as $$
begin
  begin
    if tg_op = 'INSERT' then
      if not new.gone then insert into app.photos_was(id, next_user) values (new.id, new.updated_by); end if;
    elsif old.gone is distinct from new.gone or (not new.gone and old.entry_key is distinct from new.entry_key) then
      insert into app.photos_was(id, entry_key, next_user) values (old.id, case when not old.gone then old.entry_key end, new.updated_by);
    end if;
    if random() < 0.01 then delete from app.photos_was where until < now() - interval '90 days'; end if;
  exception when others then null;
  end;
  return null;
end $$;
revoke all on function app.keep_whose() from public, anon, authenticated;
drop trigger if exists keep_whose on app.photos;
create trigger keep_whose after insert or update of gone, entry_key on app.photos for each row execute function app.keep_whose();

create or replace function app.key_ok(p_scope text[], p_key text) returns boolean
language sql stable security definer set search_path = app, public as $$
  select p_scope is null or app.cat_ok(p_scope, case
    when left(p_key, 2) = 'a|' then coalesce(
      (select coalesce(o.v->>'cat', split_part(o.v->>'past', '|', 1)) from app.overlay o where o.k = p_key and not o.gone),
      (select split_part(o.v->>'past', '|', 1) from app.overlay o where starts_with(o.k, 'a|past-') and not o.gone
          and p_key in (o.v->'was'->>'key', o.v->'line'->>'key') limit 1))
    when left(p_key, 2) in ('m|','b|','o|') then split_part(p_key, '|', 2) end) $$;

-- What it was made by that change: what the next one found there, or how it is now
create or replace function app.next_was(p_k text, p_n bigint) returns jsonb
language sql stable security definer set search_path = app, public as $$
  select case when z.n is null then (select o.v from app.overlay o where o.k = p_k and not o.gone) when not z.gone then z.v end
    from (select 1) one left join lateral (select w.n, w.gone, w.v from app.overlay_was w where w.k = p_k and w.n > p_n order by w.n limit 1) z on true $$;
create or replace function app.next_whose(p_id text, p_n bigint) returns text
language sql stable security definer set search_path = app, public as $$
  select case when z.n is null then (select p.entry_key from app.photos p where p.id = p_id and not p.gone) else z.entry_key end
    from (select 1) one left join lateral (select w.n, w.entry_key from app.photos_was w where w.id = p_id and w.n > p_n order by w.n limit 1) z on true $$;
revoke all on function app.next_was(text, bigint), app.next_whose(text, bigint) from public, anon, authenticated;

create or replace function public.r_changes(p_token text, p_device text, p_ask text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare
  u app.users; s text[]; ask jsonb := coalesce(nullif(p_ask, ''), '{}')::jsonb;
  t0 timestamptz; t1 timestamptz;
  words text := lower(nullif(ask->>'words', '')); bare text := regexp_replace(words, '[^a-z0-9]', '', 'g');
  keys text[] := (select array_agg(x) from jsonb_array_elements_text(case when jsonb_typeof(ask->'keys') = 'array' then ask->'keys' else '[]'::jsonb end) x);
  few boolean := words is not null or keys is not null;
  saves timestamptz[]; more boolean;
begin
  u := app.who(p_token, p_device);
  if not app.may_edit(u) then return json_build_object('rows', '[]'::json, 'more', false); end if;
  s := app.may_see(u);
  t0 := greatest((select min(until) from app.photos_was where id = ''), now() - interval '90 days');
  t1 := coalesce(timestamptz 'epoch' + (ask->>'before')::bigint * interval '1 microsecond', 'infinity');
  keys := coalesce(keys, '{}');
  -- a line that is not there any more is found by what it was
  if words is not null then
    keys := keys || coalesce((select array_agg(distinct case when left(w.k, 2) = 'a|' then w.k else substr(w.k, 3) end) from app.overlay_was w
      where w.until > t0 and not w.gone and jsonb_typeof(w.v) = 'object'
        and (position(words in lower(concat_ws(' ', w.v->>'unit', w.v->>'name', w.v->>'nameYiddish'))) > 0 -- k33 is K-33
          or bare <> '' and position(bare in regexp_replace(lower(w.v->>'unit'), '[^a-z0-9]', '', 'g')) > 0)), '{}');
  end if;
  select array_agg(t) into saves from (
    select t from (
      select w.until t from app.overlay_was w
       where w.until > t0 and w.until < t1 and w.next_user is not null and (u.is_admin or w.next_user = u.id)
         and (not few or w.k = any(keys) or substr(w.k, 3) = any(keys)
           -- one man on two lines, a past member, or a picture he is in
           or left(w.k, 2) = 'a|' and exists (select 1 from unnest(keys) y
                where position(to_jsonb(y)::text in concat(w.v::text, app.next_was(w.k, w.n)::text)) > 0))
      union
      select f.until from app.photos_was f
       where f.until > t0 and f.until < t1 and f.id <> '' and f.next_user is not null and (u.is_admin or f.next_user = u.id)
         and (not few or f.entry_key = any(keys) or app.next_whose(f.id, f.n) = any(keys))
    ) x order by t desc limit 121) l;
  more := coalesce(array_length(saves, 1), 0) > 120;
  if more then saves := saves[1:120]; end if;
  return json_build_object('more', more, 'next', floor(extract(epoch from saves[array_length(saves, 1)]) * 1000000)::bigint,
    'since', floor(extract(epoch from t0) * 1000)::bigint, 'rows', coalesce((
    select json_agg(case when r.kind = 'f' then json_build_array(r.t, r.who, r.k, r.was, r.now, r.type, r.created, r.kept)
        else json_build_array(r.t, r.who, r.k, r.was, r.now) end order by r.t desc, r.kind desc, r.n desc)
      from (
        select q.*, bool_and(q.ok) over (partition by q.t, q.by_id) whole from (
          select 'e' kind, w.n, floor(extract(epoch from w.until) * 1000000)::bigint t, w.next_user by_id, w.k,
              case when w.next_user is distinct from u.id then coalesce(nullif(b.name, ''), split_part(b.email, '@', 1), '') end who,
              to_json(case when not w.gone then w.v end) was, to_json(x.v) now, null::text type, null::bigint created, null::int kept,
              s is null or coalesce(app.cat_ok(s, coalesce(case when left(w.k, 2) = 'a|' then coalesce(w.v->>'cat', x.v->>'cat', split_part(coalesce(w.v->>'past', x.v->>'past'), '|', 1))
                when substr(w.k, 3, 2) in ('m|', 'b|') then split_part(w.k, '|', 3) end)), true) ok
            from app.overlay_was w left join app.users b on b.id = w.next_user
            cross join lateral (select app.next_was(w.k, w.n) v) x
           where w.until = any(saves) and w.next_user is not null and (u.is_admin or w.next_user = u.id)
          union all
          select 'f', f.n, floor(extract(epoch from f.until) * 1000000)::bigint, f.next_user, 'f|' || f.id,
              case when f.next_user is distinct from u.id then coalesce(nullif(b.name, ''), split_part(b.email, '@', 1), '') end,
              to_json(f.entry_key), to_json(app.next_whose(f.id, f.n)), p.type, p.created,
              case when exists (select 1 from app.photos_bin g where g.id = f.id and g.data is not null) then 1 else 0 end, true
            from app.photos_was f join app.photos p on p.id = f.id left join app.users b on b.id = f.next_user
           where f.until = any(saves) and f.next_user is not null and (u.is_admin or f.next_user = u.id)
        ) q
      ) r where r.whole), '[]'::json));
end $$;

create or replace function public.r_photo_get(p_token text, p_device text, p_id text) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if starts_with(p_id, 'was:') then
    return (select b.data from app.photos_bin b where b.id = substr(p_id, 5) and b.data is not null
      and (u.is_admin or app.may_edit(u) and exists (select 1 from app.photos p where p.id = b.id and p.gone and p.updated_by = u.id))
      order by b.binned_at desc limit 1);
  end if;
  return (select data from app.photos where id = p_id and not gone and app.key_ok(app.may_see(u), entry_key));
end $$;

create or replace function public.r_part(p_token text, p_device text, p_what text, p_arg text, p_at int, p_size int) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare t text; b bytea; at int := greatest(coalesce(p_at, 0), 0); size int := least(greatest(coalesce(p_size, 0), 1000), 200000); d app.devices;
begin
  if p_what in ('r_photo_get', 'r_profile_photo', 'r_share_get', 'r_share_box') then
    if p_what = 'r_photo_get' then t := public.r_photo_get(p_token, p_device, p_arg);
    elsif p_what = 'r_share_get' then t := public.r_share_get(p_token, p_device, p_arg::bigint);
    elsif p_what = 'r_share_box' then t := public.r_share_box(p_token, p_device);
    else t := public.r_profile_photo(p_token, p_device, nullif(p_arg, 'null')::uuid); end if;
    if t is null then return json_build_object('n', 0); end if;
    return json_build_object('n', length(t), 'h', md5(t), 't', substr(t, at + 1, size));
  elsif p_what = 'r_base' then t := public.r_base(p_token, p_device, p_arg::bigint)::text;
  elsif p_what = 'r_pull' then t := public.r_pull(p_token, p_device, p_arg::bigint)::text;
  elsif p_what = 'r_photo_went' then t := public.r_photo_went(p_token, p_device)::text;
  elsif p_what = 'r_changes' then t := public.r_changes(p_token, p_device, p_arg)::text;
  else raise exception 'no_such_part'; end if;
  b := convert_to(t, 'UTF8');
  begin
    select * into d from app.devices where token_hash = app.sha(p_token);
    delete from app.part_log where app.part_log.at < now() - interval '2 days';
    insert into app.part_log(user_id, label, what, n, from_at, size) values (d.user_id, d.label, p_what, length(b), at, size);
  exception when others then null;
  end;
  -- the pieces are cut in bytes, so they travel as base64: a Hebrew letter may be in two of them
  return json_build_object('n', length(b), 'h', md5(b), 'b', replace(encode(substring(b from at + 1 for size), 'base64'), E'\n', ''));
end $$;
revoke all on function public.r_changes(text, text, text) from public;
grant execute on function public.r_changes(text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
