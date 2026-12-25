-- Everybody gets a Shortcut of his own for the Share list of his iPhone. Where his pictures go is in it already, so
-- nobody has to paste a link. An iPhone only takes a signed one, so some are made ahead (scripts/make-shortcut.py):
-- the id is what stands in the file, and it is nobody's till somebody sets it up. All it can do is bring him pictures.
-- Run after 015; safe to run again.
begin;
create table if not exists app.share_box(
  id text primary key check (id ~ '^[0-9a-f]{32}$'),
  file bytea not null,
  user_id uuid unique references app.users(id) on delete cascade,
  at timestamptz not null default now()
);
alter table app.share_box enable row level security;
revoke all on app.share_box from public, anon, authenticated;

-- His Shortcut (base64), always the same one; the first time it is the next one that is nobody's.
create or replace function public.r_share_box(p_token text, p_device text) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; f bytea;
begin
  u := app.who(p_token, p_device);
  if not app.may_edit(u) then return null; end if;
  perform pg_advisory_xact_lock(hashtext('share|' || u.id));
  select file into f from app.share_box where user_id = u.id;
  if f is null then
    update app.share_box set user_id = u.id, at = now()
      where id = (select id from app.share_box where user_id is null order by at, id limit 1 for update skip locked) returning file into f;
  end if;
  return replace(encode(f, 'base64'), E'\n', '');
end $$;
revoke all on function public.r_share_box(text,text) from public;
grant execute on function public.r_share_box(text,text) to anon, authenticated;

-- As in 015_share_unit.sql, and x-share-key may also be the id of his Shortcut. (The first ones came with a link to
-- paste, app.share_key: it goes on for the phones that have one.)
create or replace function public.r_share_put(bytea) returns json
language plpgsql security definer set search_path = app, extensions, public set statement_timeout = '20s' as $$
declare u app.users; n int; h json := current_setting('request.headers', true)::json; k text := coalesce(h->>'x-share-key', ''); what text := coalesce(h->>'x-share-type', ''); w text; same bigint;
begin
  if k ~ '^[0-9a-f]{32}$' then
    select x.* into u from app.users x where x.active and app.may_edit(x) and (app.share_key(x.id) = k or x.id = (select b.user_id from app.share_box b where b.id = k));
  end if;
  if u.id is null then return json_build_object('error', 'link'); end if;
  w := nullif(trim(left(convert_from(decode(coalesce(h->>'x-share-unit', ''), 'base64'), 'UTF8'), 60)), '');
  if what <> 'text/plain' then
    if what !~ '^(image|video)/[a-z0-9]+$' then return json_build_object('error', 'type'); end if;
    if coalesce(octet_length($1), 0) not between 100 and 10000000 then return json_build_object('error', 'big'); end if;
    delete from app.share_wait where at < now() - interval '30 days';
  end if;
  perform pg_advisory_xact_lock(hashtext('share|' || u.id));
  select count(*) into n from app.share_wait where user_id = u.id;
  if what <> 'text/plain' then
    -- sent once more, because the answer got lost: it is there already
    select id into same from app.share_wait where user_id = u.id and octet_length(data) = octet_length($1) and data = $1 limit 1;
    if same is not null then
      update app.share_wait set unit = w where id = same and w is not null;
    elsif n >= 60 or (select sum(octet_length(data)) from app.share_wait) > 100000000 then
      return json_build_object('error', 'full', 'n', n);
    else
      insert into app.share_wait(user_id, type, data, unit) values (u.id, what, $1, w);
      n := n + 1;
    end if;
  end if;
  return json_build_object('n', n, 'of', (select count(*) from app.share_wait where user_id = u.id and unit = w));
end $$;

-- A phone behind a filter gets his Shortcut in pieces too. The rest is as in 014_share.sql.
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
notify pgrst, 'reload schema';
commit;
