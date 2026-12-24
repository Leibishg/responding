-- On the live server since 2026-12-24.
-- Everyone who has a login changes his own name and his own photo; a founder may do it for
-- anybody. The photo has its own table, the table of the logins stays as it is. The phones
-- get only when it was changed, and ask for the photo itself when that is news to them.
-- Run after 009; safe to run again.
begin;
create table if not exists app.user_photos(
  user_id uuid primary key references app.users(id) on delete cascade,
  at bigint not null, data text not null
);
alter table app.user_photos enable row level security;
revoke all on app.user_photos from public, anon, authenticated;

create or replace function app.account(u app.users) returns jsonb
language sql stable as $$ select jsonb_build_object('email', u.email, 'name', u.name, 'admin', u.is_admin,
     'edit', app.may_edit(u), 'scope', to_jsonb(app.may_see(u)),
     'photo', (select p.at from app.user_photos p where p.user_id = u.id)) $$;

-- p_name, p_photo (a JPEG in base64, '' takes it off): what is not sent stays as it is.
create or replace function public.r_profile(p_token text, p_device text, p_name text default null, p_photo text default null, p_user uuid default null) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; him uuid; n text := left(btrim(regexp_replace(p_name, '\s+', ' ', 'g')), 60);
begin
  u := app.who(p_token, p_device);
  him := coalesce(p_user, u.id);
  if him <> u.id and not u.is_admin then raise exception 'not_admin'; end if;
  if n = '' then raise exception 'no_name'; end if;
  if p_photo <> '' and (length(p_photo) > 1000000 or p_photo !~ '^/9j/[A-Za-z0-9+/]+=*$') then raise exception 'bad_photo'; end if;
  if n is not null then update app.users set name = n where id = him; end if;
  if p_photo = '' then delete from app.user_photos where user_id = him;
  elsif p_photo is not null then
    insert into app.user_photos(user_id, at, data) values (him, (extract(epoch from clock_timestamp()) * 1000)::bigint, p_photo)
    on conflict (user_id) do update set at = excluded.at, data = excluded.data;
  end if;
  select * into u from app.users where id = him;
  if not found then raise exception 'no_user'; end if;
  return app.account(u)::json;
end $$;

-- The photo itself, in base64: his own, for a founder anybody's
create or replace function public.r_profile_photo(p_token text, p_device text, p_user uuid default null) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if coalesce(p_user, u.id) <> u.id and not u.is_admin then raise exception 'not_admin'; end if;
  return (select p.data from app.user_photos p where p.user_id = coalesce(p_user, u.id));
end $$;

create or replace function public.r_admin_users(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  return coalesce((select json_agg(json_build_object('id',u.id,'email',u.email,'name',u.name,
     'admin',u.is_admin,'active',u.active,'edit',app.may_edit(u),'scope',app.may_see(u),
     'photo',(select p.at from app.user_photos p where p.user_id = u.id),
     'phone',exists(select 1 from app.devices d where d.user_id = u.id),
     'phones',(select count(*) from app.devices d where d.user_id = u.id),
     'maxPhones',u.max_devices,
     'phoneLabel',(select string_agg(nullif(d.label,''), ', ' order by d.created_at)
                     from app.devices d where d.user_id = u.id),
     'devices',coalesce((select json_agg(json_build_object('id',app.dev_mark(d.device_id),'label',d.label,
          'in',d.token_hash is not null,'since',d.created_at,'seen',d.last_seen,
          'here',d.device_id = p_device) order by d.last_seen desc nulls last)
        from app.devices d where d.user_id = u.id), '[]'::json),
     'waiting',u.invite_hash is not null,'lastSeen',u.last_seen) order by u.is_admin desc, lower(u.name), u.email)
     from app.users u), '[]'::json);
end $$;

-- A phone behind a filter gets the photo in pieces too (see 007)
create or replace function public.r_part(p_token text, p_device text, p_what text, p_arg text, p_at int, p_size int) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare t text; b bytea; at int := greatest(coalesce(p_at, 0), 0); size int := least(greatest(coalesce(p_size, 0), 1000), 200000); d app.devices;
begin
  if p_what in ('r_photo_get', 'r_profile_photo') then
    if p_what = 'r_photo_get' then t := public.r_photo_get(p_token, p_device, p_arg);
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

revoke all on function app.account(app.users) from public, anon, authenticated;
revoke all on function public.r_profile(text,text,text,text,uuid) from public;
revoke all on function public.r_profile_photo(text,text,uuid) from public;
grant execute on function public.r_profile(text,text,text,text,uuid) to anon, authenticated;
grant execute on function public.r_profile_photo(text,text,uuid) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
