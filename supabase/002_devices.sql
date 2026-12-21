-- Up to 3 phones per login (was 1). Run after schema.sql; safe to run again.
-- Also: giving someone a new code no longer logs them out anywhere.
alter table app.users add column if not exists max_devices int not null default 3;

create table if not exists app.devices(
  user_id uuid not null references app.users(id) on delete cascade,
  device_id text not null,
  label text not null default '',
  token_hash text,
  created_at timestamptz not null default now(),
  last_seen timestamptz,
  primary key (user_id, device_id)
);
create index if not exists devices_token on app.devices(token_hash);

-- Move the one phone each person had into the new table.
insert into app.devices(user_id, device_id, label, token_hash, last_seen)
  select id, device_id, device_label, token_hash, last_seen from app.users
   where device_id is not null
on conflict do nothing;
update app.users set device_id = null, token_hash = null where device_id is not null;

-- Who is calling: a valid token on the phone it was issued to.
create or replace function app.who(p_token text, p_device text) returns app.users
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; d app.devices;
begin
  select * into d from app.devices where token_hash = app.sha(coalesce(p_token,''));
  if not found then raise exception 'signed_out'; end if;
  select * into u from app.users where id = d.user_id and active;
  if not found then raise exception 'signed_out'; end if;
  if d.device_id is distinct from p_device then raise exception 'other_device'; end if;
  update app.devices set last_seen = now() where user_id = d.user_id and device_id = d.device_id;
  update app.users set last_seen = now() where id = u.id;
  return u;
end $$;

-- Log this phone in (a new phone takes a free place). Returns the token.
create or replace function app.claim_device(p_user uuid, p_device text, p_label text)
returns text language plpgsql security definer set search_path = app, extensions, public as $$
declare t text := app.new_token(); lim int; n int;
begin
  if coalesce(p_device,'') = '' then raise exception 'no_device'; end if;
  update app.devices set token_hash = app.sha(t), last_seen = now()
   where user_id = p_user and device_id = p_device;
  if found then return t; end if;
  select max_devices into lim from app.users where id = p_user;
  select count(*) into n from app.devices where user_id = p_user;
  if n >= coalesce(lim, 3) then raise exception 'too_many_devices'; end if;
  insert into app.devices(user_id, device_id, label, token_hash, last_seen)
    values (p_user, p_device, left(coalesce(p_label,''), 120), app.sha(t), now());
  return t;
end $$;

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
    return json_build_object('error', 'bad_code');
  end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'short_password'; end if;
  t := app.claim_device(u.id, p_device, p_label);
  update app.users set pw_hash = extensions.crypt(p_password, extensions.gen_salt('bf', 10)),
    invite_hash = null, invite_expires = null, failed = 0, locked_until = null, last_seen = now()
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
    return json_build_object('error', 'bad_login');
  end if;
  t := app.claim_device(u.id, p_device, p_label);
  update app.users set failed = 0, locked_until = null, last_seen = now() where id = u.id;
  return json_build_object('token', t, 'email', u.email, 'name', u.name, 'admin', u.is_admin);
end $$;

create or replace function public.r_logout(p_token text, p_device text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  update app.devices set token_hash = null
   where token_hash = app.sha(coalesce(p_token,'')) and device_id = p_device;
end $$;

create or replace function public.r_admin_users(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  return coalesce((select json_agg(json_build_object('id',u.id,'email',u.email,'name',u.name,
     'admin',u.is_admin,'active',u.active,
     'phone',exists(select 1 from app.devices d where d.user_id = u.id),
     'phones',(select count(*) from app.devices d where d.user_id = u.id),
     'maxPhones',u.max_devices,
     'phoneLabel',(select string_agg(nullif(d.label,''), ', ' order by d.created_at)
                     from app.devices d where d.user_id = u.id),
     'waiting',u.invite_hash is not null,'lastSeen',u.last_seen) order by lower(u.name), u.email)
     from app.users u), '[]'::json);
end $$;

-- Add a person, or give an existing one a new code. Nobody is logged out
-- and the old password keeps working; the code sets a new one.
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
    active = true, failed = 0, locked_until = null;
  return json_build_object('email', e, 'code', code);
end $$;

-- Release phones: frees all of the person's phones.
create or replace function public.r_admin_release(p_token text, p_device text, p_user uuid)
returns void language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  delete from app.devices where user_id = p_user;
end $$;

create or replace function public.r_admin_block(p_token text, p_device text, p_user uuid,
  p_active boolean) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare me app.users;
begin
  me := app.admin(p_token, p_device);
  if p_user = me.id then raise exception 'not_yourself'; end if;
  update app.users set active = p_active where id = p_user;
  if not p_active then update app.devices set token_hash = null where user_id = p_user; end if;
end $$;

revoke all on table app.devices from public, anon, authenticated;
revoke all on function app.claim_device(uuid, text, text) from public, anon, authenticated;
