-- Pictures out of the Share list of an iPhone. An iPhone does not let a web app into that list, only a
-- Shortcut. The Shortcut sends what is shared to a link of the one who shares it (functions/share). Here it
-- waits for him, and his phone takes it when he opens the app.
-- Run after 013; safe to run again.
begin;
create table if not exists app.share_wait(
  id bigint generated always as identity primary key,
  user_id uuid not null references app.users(id) on delete cascade,
  type text not null,
  data bytea not null,
  at timestamptz not null default now()
);
create index if not exists share_wait_user on app.share_wait(user_id, id);
alter table app.share_wait alter column data set storage external; -- a picture gets no smaller
alter table app.share_wait enable row level security;
revoke all on app.share_wait from public, anon, authenticated;

-- What stands in his link. It is made of a secret that never leaves the server (012_finger.sql), so it is the
-- same one every time and is kept nowhere. All it can do is bring him pictures.
create or replace function app.share_key(p_user uuid) returns text
language sql stable security definer set search_path = app, extensions, public as $$
  select left(encode(extensions.hmac(convert_to('share|' || p_user, 'UTF8'), (select s from app.key_seal), 'sha256'), 'hex'), 32)
$$;
revoke all on function app.share_key(uuid) from public, anon, authenticated;

create or replace function public.r_share_link(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if not app.may_edit(u) then return json_build_object('error', 'not_allowed'); end if;
  return json_build_object('key', app.share_key(u.id));
end $$;

-- One picture or video comes in, as it is; whose link it came to and what it is stand in the headers.
-- How many wait for him now, or why it was not taken.
create or replace function public.r_share_put(bytea) returns json
language plpgsql security definer set search_path = app, extensions, public set statement_timeout = '20s' as $$
declare u app.users; n int; h json := current_setting('request.headers', true)::json; k text := coalesce(h->>'x-share-key', ''); what text := coalesce(h->>'x-share-type', '');
begin
  if k ~ '^[0-9a-f]{32}$' then select * into u from app.users x where x.active and app.may_edit(x) and app.share_key(x.id) = k; end if;
  if u.id is null then return json_build_object('error', 'link'); end if;
  if what !~ '^(image|video)/[a-z0-9]+$' then return json_build_object('error', 'type'); end if;
  if coalesce(octet_length($1), 0) not between 100 and 10000000 then return json_build_object('error', 'big'); end if;
  delete from app.share_wait where at < now() - interval '30 days';
  perform pg_advisory_xact_lock(hashtext('share|' || u.id));
  select count(*) into n from app.share_wait where user_id = u.id;
  if n >= 60 or (select sum(octet_length(data)) from app.share_wait) > 100000000 then return json_build_object('error', 'full', 'n', n); end if;
  -- sent once more because the answer got lost: it is there already
  if not exists(select 1 from app.share_wait where user_id = u.id and octet_length(data) = octet_length($1) and data = $1) then
    insert into app.share_wait(user_id, type, data) values (u.id, what, $1);
    n := n + 1;
  end if;
  return json_build_object('n', n);
end $$;

-- One that waits for him: what it is, a comma, and the picture. It stays here till his phone has kept it.
create or replace function public.r_share_get(p_token text, p_device text, p_id bigint) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  return (select type || ',' || replace(encode(data, 'base64'), E'\n', '') from app.share_wait where user_id = u.id and id = p_id);
end $$;

create or replace function public.r_share_done(p_token text, p_device text, p_ids bigint[]) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  delete from app.share_wait where user_id = u.id and id = any(p_ids);
end $$;

-- r_me also says which ones wait for him, when some do. The rest is as in 006_tell.sql.
create or replace function public.r_me(p_token text, p_device text, p_label text default null) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; o jsonb; w jsonb;
begin
  u := app.who(p_token, p_device);
  if nullif(p_label, '') is not null then
    update app.devices set label = left(p_label, 120) where user_id = u.id and device_id = p_device;
    if p_label like '%(automated)' then perform app.note_login('program', u.id, u.email, p_label, p_device); end if;
  end if;
  o := app.account(u);
  if u.is_admin then o := o || jsonb_build_object('logins', (select count(*) from app.log_news(u.id, p_device))); end if;
  if u.told then o := o || jsonb_build_object('told', true, 'shares', (select count(*) from app.share_log where not seen),
    'phone', exists(select 1 from app.phones where user_id = u.id and device_id = p_device)); end if;
  select jsonb_agg(id order by id) into w from app.share_wait where user_id = u.id;
  if w is not null then o := o || jsonb_build_object('waiting', w); end if;
  return o::json;
end $$;

-- A phone behind a filter gets these in pieces too. The rest is as in 010_profile.sql.
create or replace function public.r_part(p_token text, p_device text, p_what text, p_arg text, p_at int, p_size int) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare t text; b bytea; at int := greatest(coalesce(p_at, 0), 0); size int := least(greatest(coalesce(p_size, 0), 1000), 200000); d app.devices;
begin
  if p_what in ('r_photo_get', 'r_profile_photo', 'r_share_get') then
    if p_what = 'r_photo_get' then t := public.r_photo_get(p_token, p_device, p_arg);
    elsif p_what = 'r_share_get' then t := public.r_share_get(p_token, p_device, p_arg::bigint);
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

revoke all on function public.r_share_link(text,text), public.r_share_put(bytea), public.r_share_get(text,text,bigint), public.r_share_done(text,text,bigint[]) from public;
grant execute on function public.r_share_link(text,text), public.r_share_put(bytea), public.r_share_get(text,text,bigint), public.r_share_done(text,text,bigint[]) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
