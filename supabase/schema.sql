-- Responding app: shared data + login. All tables live in the private "app"
-- schema (not reachable from the web). The app talks only to the r_* functions.
create extension if not exists pgcrypto with schema extensions;
create schema if not exists app;
revoke all on schema app from public, anon, authenticated;

create sequence if not exists app.rev_seq;

create table if not exists app.users(
  id uuid primary key default gen_random_uuid(),
  email text unique not null,
  name text not null default '',
  is_admin boolean not null default false,
  active boolean not null default true,
  invite_hash text,
  invite_expires timestamptz,
  pw_hash text,
  device_id text,
  device_label text not null default '',
  token_hash text,
  failed int not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  last_seen timestamptz
);

-- One row per edit key: "e|<entry>" edited fields, "d|<entry>" deleted,
-- "a|<id>" added member, "p|<entry>" chosen profile photo.
create table if not exists app.overlay(
  k text primary key,
  v jsonb,
  gone boolean not null default false,
  rev bigint not null default nextval('app.rev_seq'),
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create index if not exists overlay_rev on app.overlay(rev);

create table if not exists app.photos(
  id text primary key,
  entry_key text not null,
  type text not null default 'image/jpeg',
  data text,
  created bigint not null default 0,
  gone boolean not null default false,
  rev bigint not null default nextval('app.rev_seq'),
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create index if not exists photos_rev on app.photos(rev);

-- ---------- helpers ----------
create or replace function app.sha(t text) returns text language sql immutable as
$$ select encode(extensions.digest(t, 'sha256'), 'hex') $$;

create or replace function app.new_token() returns text language sql as
$$ select encode(extensions.gen_random_bytes(32), 'hex') $$;

-- Who is calling: valid token on the phone it was issued to, else error.
create or replace function app.who(p_token text, p_device text) returns app.users
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  select * into u from app.users
   where token_hash = app.sha(coalesce(p_token,'')) and active;
  if not found then raise exception 'signed_out'; end if;
  if u.device_id is distinct from p_device then raise exception 'other_device'; end if;
  update app.users set last_seen = now() where id = u.id;
  return u;
end $$;

-- ---------- login ----------
create or replace function public.r_first_login(p_email text, p_code text, p_password text,
  p_device text, p_label text default '') returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; t text;
begin
  select * into u from app.users where email = lower(trim(p_email)) and active;
  if not found or u.invite_hash is null then raise exception 'bad_code'; end if;
  if u.locked_until > now() then raise exception 'locked'; end if;
  if u.invite_expires < now() then raise exception 'code_expired'; end if;
  if u.invite_hash <> extensions.crypt(trim(p_code), u.invite_hash) then
    update app.users set failed = failed + 1,
      locked_until = case when failed + 1 >= 8 then now() + interval '15 minutes' end
     where id = u.id;
    return json_build_object('error', 'bad_code');  -- return, not raise, so the counter is kept
  end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'short_password'; end if;
  if coalesce(p_device,'') = '' then raise exception 'no_device'; end if;
  if u.device_id is not null and u.device_id <> p_device then raise exception 'other_device'; end if;
  t := app.new_token();
  update app.users set pw_hash = extensions.crypt(p_password, extensions.gen_salt('bf', 10)),
    invite_hash = null, invite_expires = null, device_id = p_device,
    device_label = left(coalesce(p_label,''), 120),
    token_hash = app.sha(t), failed = 0, locked_until = null, last_seen = now()
   where id = u.id;
  return json_build_object('token', t, 'email', u.email, 'name', u.name, 'admin', u.is_admin);
end $$;

create or replace function public.r_login(p_email text, p_password text, p_device text,
  p_label text default '') returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; t text;
begin
  select * into u from app.users where email = lower(trim(p_email)) and active;
  if not found or u.pw_hash is null then raise exception 'bad_login'; end if;
  if u.locked_until > now() then raise exception 'locked'; end if;
  if u.pw_hash <> extensions.crypt(coalesce(p_password,''), u.pw_hash) then
    update app.users set failed = failed + 1,
      locked_until = case when failed + 1 >= 8 then now() + interval '15 minutes' end
     where id = u.id;
    return json_build_object('error', 'bad_login');  -- return, not raise, so the counter is kept
  end if;
  if u.device_id is not null and u.device_id <> p_device then raise exception 'other_device'; end if;
  t := app.new_token();
  update app.users set device_id = p_device,
    device_label = case when device_id is null then left(coalesce(p_label,''),120) else device_label end,
    token_hash = app.sha(t), failed = 0, locked_until = null, last_seen = now()
   where id = u.id;
  return json_build_object('token', t, 'email', u.email, 'name', u.name, 'admin', u.is_admin);
end $$;

create or replace function public.r_me(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  return json_build_object('email', u.email, 'name', u.name, 'admin', u.is_admin);
end $$;

-- Lock button: ends this phone's session (the phone stays the registered one).
create or replace function public.r_logout(p_token text, p_device text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  update app.users set token_hash = null
   where token_hash = app.sha(coalesce(p_token,'')) and device_id = p_device;
end $$;

-- ---------- shared data ----------
create or replace function public.r_pull(p_token text, p_device text, p_since bigint)
returns json language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  return json_build_object(
    'rev', (select coalesce(max(r),0) from (select max(rev) r from app.overlay
              union all select max(rev) from app.photos) x),
    'overlay', coalesce((select json_agg(json_build_object('k',k,'v',v,'gone',gone,'rev',rev) order by rev)
       from app.overlay where rev > coalesce(p_since,0)), '[]'::json),
    'photos', coalesce((select json_agg(json_build_object('id',id,'entryKey',entry_key,'type',type,
       'created',created,'gone',gone,'rev',rev) order by rev)
       from app.photos where rev > coalesce(p_since,0)), '[]'::json));
end $$;

create or replace function public.r_push(p_token text, p_device text, p_rows jsonb)
returns json language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; r jsonb; n int := 0;
begin
  u := app.who(p_token, p_device);
  for r in select * from jsonb_array_elements(coalesce(p_rows,'[]'::jsonb)) loop
    if left(r->>'k',2) not in ('e|','d|','a|','p|') then continue; end if;
    insert into app.overlay(k, v, gone, updated_by)
      values (r->>'k', r->'v', coalesce((r->>'gone')::boolean,false), u.id)
    on conflict (k) do update set v = excluded.v, gone = excluded.gone,
      rev = nextval('app.rev_seq'), updated_at = now(), updated_by = u.id;
    n := n + 1;
  end loop;
  return json_build_object('saved', n);
end $$;

create or replace function public.r_photo_put(p_token text, p_device text, p_id text,
  p_entry text, p_type text, p_data text, p_created bigint) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if length(coalesce(p_data,'')) > 3000000 then raise exception 'photo_too_big'; end if;
  insert into app.photos(id, entry_key, type, data, created, updated_by)
    values (p_id, p_entry, coalesce(p_type,'image/jpeg'), p_data, coalesce(p_created,0), u.id)
  on conflict (id) do update set entry_key = excluded.entry_key, type = excluded.type,
    data = excluded.data, gone = false, rev = nextval('app.rev_seq'),
    updated_at = now(), updated_by = u.id;
end $$;

create or replace function public.r_photo_get(p_token text, p_device text, p_id text) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  return (select data from app.photos where id = p_id and not gone);
end $$;

create or replace function public.r_photo_del(p_token text, p_device text, p_id text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  update app.photos set gone = true, data = null, rev = nextval('app.rev_seq'),
    updated_at = now(), updated_by = u.id where id = p_id;
end $$;

-- ---------- admin ----------
create or replace function app.admin(p_token text, p_device text) returns app.users
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if not u.is_admin then raise exception 'not_admin'; end if;
  return u;
end $$;

create or replace function public.r_admin_users(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  return coalesce((select json_agg(json_build_object('id',id,'email',email,'name',name,
     'admin',is_admin,'active',active,'phone',device_id is not null,'phoneLabel',device_label,
     'waiting',invite_hash is not null,'lastSeen',last_seen) order by lower(name), email)
     from app.users), '[]'::json);
end $$;

-- Add a person (or give an existing one a new first-time code). Returns the code.
create or replace function public.r_admin_invite(p_token text, p_device text, p_email text,
  p_name text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare code text; e text := lower(trim(p_email));
begin
  perform app.admin(p_token, p_device);
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad_email'; end if;
  code := lpad((floor(random()*1000000))::int::text, 6, '0');
  insert into app.users(email, name, invite_hash, invite_expires)
    values (e, trim(coalesce(p_name,'')), extensions.crypt(code, extensions.gen_salt('bf', 8)), now() + interval '14 days')
  on conflict (email) do update set
    name = case when trim(coalesce(p_name,'')) <> '' then trim(p_name) else app.users.name end,
    invite_hash = excluded.invite_hash, invite_expires = excluded.invite_expires,
    pw_hash = null, token_hash = null, active = true, failed = 0, locked_until = null;
  return json_build_object('email', e, 'code', code);
end $$;

-- New phone: frees the person's phone so they can log in on another one.
create or replace function public.r_admin_release(p_token text, p_device text, p_user uuid)
returns void language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  update app.users set device_id = null, device_label = '', token_hash = null where id = p_user;
end $$;

create or replace function public.r_admin_block(p_token text, p_device text, p_user uuid,
  p_active boolean) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare me app.users;
begin
  me := app.admin(p_token, p_device);
  if p_user = me.id then raise exception 'not_yourself'; end if;
  update app.users set active = p_active, token_hash = case when p_active then token_hash end
   where id = p_user;
end $$;

create or replace function public.r_admin_set_admin(p_token text, p_device text, p_user uuid,
  p_admin boolean) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare me app.users;
begin
  me := app.admin(p_token, p_device);
  if p_user = me.id then raise exception 'not_yourself'; end if;
  update app.users set is_admin = p_admin where id = p_user;
end $$;

-- Only the r_* functions are callable from the app.
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'r\_%' loop
    execute format('revoke all on function %s from public', f.sig);
    execute format('grant execute on function %s to anon, authenticated', f.sig);
  end loop;
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'app' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;

-- ---------- built-in directory data (members + OC), readable only after login ----------
create table if not exists app.base(
  id int primary key default 1 check (id = 1),
  data jsonb not null,
  rev bigint not null default nextval('app.rev_seq'),
  updated_at timestamptz not null default now()
);

create or replace function public.r_base(p_token text, p_device text, p_have bigint)
returns json language plpgsql security definer set search_path = app, extensions, public as $$
declare b app.base;
begin
  perform app.who(p_token, p_device);
  select * into b from app.base where id = 1;
  if not found then return json_build_object('rev', 0); end if;
  if b.rev = coalesce(p_have, -1) then return json_build_object('rev', b.rev); end if;
  return json_build_object('rev', b.rev, 'data', b.data);
end $$;
revoke all on function public.r_base(text,text,bigint) from public;
grant execute on function public.r_base(text,text,bigint) to anon, authenticated;
