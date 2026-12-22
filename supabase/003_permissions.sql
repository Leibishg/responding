-- Who may do what. Run after 002_devices.sql; safe to run again.
-- is_admin: a founder. Sees and changes everything, and only founders give
-- people access. Everyone else: can_edit (else only see) and scope (what he
-- sees; null = everything). Checked here, on the server, for every call.
alter table app.users add column if not exists can_edit boolean not null default false;
alter table app.users add column if not exists scope text[];

-- A category's group: all the Hatzalahs, and so on. A scope holds
-- category names and these group names.
create or replace function app.cat_group(p_cat text) returns text language sql immutable as $$
  select case
    when p_cat in ('EMS','OOA EMS') then 'EMS'
    when p_cat in ('FD','OCFD','OOA FD') then 'FD'
    when p_cat ~ ' (Hatzalah|Shomrim|Chaveirim)$' then '*' || substring(p_cat from '[^ ]+$')
  end $$;

create or replace function app.cat_ok(p_scope text[], p_cat text) returns boolean language sql immutable as $$
  select p_scope is null or coalesce(p_cat = any(p_scope), false)
    or coalesce(app.cat_group(p_cat) = any(p_scope), false) $$;

-- An entry's key names its category, but for an added one: that is in its row.
create or replace function app.key_ok(p_scope text[], p_key text) returns boolean
language sql stable security definer set search_path = app, public as $$
  select p_scope is null or app.cat_ok(p_scope, case
    when left(p_key, 2) = 'a|' then (select o.v->>'cat' from app.overlay o where o.k = p_key and not o.gone)
    when left(p_key, 2) in ('m|','b|') then split_part(p_key, '|', 2) end) $$;

create or replace function app.row_ok(p_scope text[], p_k text, p_v jsonb) returns boolean
language sql stable security definer set search_path = app, public as $$
  select case
    when p_scope is null then true
    when left(p_k, 2) <> 'a|' then app.key_ok(p_scope, substr(p_k, 3))
    when jsonb_typeof(p_v) is distinct from 'object' then false
    when p_v ? 'same' then app.key_ok(p_scope, p_v->'same'->>0) and app.key_ok(p_scope, p_v->'same'->>1)
    when p_v ? 'box' then app.cat_ok(p_scope, p_v->>'box')
    else app.cat_ok(p_scope, p_v->>'cat') end $$;

create or replace function app.may_edit(u app.users) returns boolean language sql immutable as
$$ select u.is_admin or u.can_edit $$;
create or replace function app.may_see(u app.users) returns text[] language sql immutable as
$$ select case when u.is_admin then null else u.scope end $$;
create or replace function app.account(u app.users) returns jsonb language sql immutable as
$$ select jsonb_build_object('email', u.email, 'name', u.name, 'admin', u.is_admin,
     'edit', app.may_edit(u), 'scope', to_jsonb(app.may_see(u))) $$;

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
    return json_build_object('error', 'bad_code');
  end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'short_password'; end if;
  t := app.claim_device(u.id, p_device, p_label);
  update app.users set pw_hash = extensions.crypt(p_password, extensions.gen_salt('bf', 10)),
    invite_hash = null, invite_expires = null, failed = 0, locked_until = null, last_seen = now()
   where id = u.id;
  return (app.account(u) || jsonb_build_object('token', t))::json;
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
  return (app.account(u) || jsonb_build_object('token', t))::json;
end $$;

create or replace function public.r_me(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  return app.account(u)::json;
end $$;

-- ---------- shared data ----------
-- Built-in lists: the ones he may not see are left out.
create or replace function public.r_base(p_token text, p_device text, p_have bigint)
returns json language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; s text[]; b app.base; d jsonb;
begin
  u := app.who(p_token, p_device);
  s := app.may_see(u);
  select * into b from app.base where id = 1;
  if not found then return json_build_object('rev', 0); end if;
  if b.rev = coalesce(p_have, -1) then return json_build_object('rev', b.rev); end if;
  if s is null then return json_build_object('rev', b.rev, 'data', b.data); end if;
  d := jsonb_build_object(
    'OC', jsonb_build_object('sections', coalesce((select jsonb_agg(x order by n)
       from jsonb_array_elements(b.data->'OC'->'sections') with ordinality t(x, n)
       where app.cat_ok(s, x->>'category')), '[]'::jsonb)),
    'MEMBERS', (select jsonb_object_agg(key, case when app.cat_ok(s, case key
         when 'hatzalah' then 'KJ Hatzalah' when 'fd' then 'KJ FD'
         when 'catskills' then 'Catskills Hatzalah' when 'williamsburg' then 'Williamsburg Hatzalah'
         when 'shomrim' then 'Williamsburg Shomrim' when 'richmond' then 'Riverdale Hatzalah'
         when 'washheights' then 'Washington Heights Hatzalah' when 'flatbush' then 'Flatbush Hatzalah'
         when 'boropark' then 'Boro Park Hatzalah' when 'eastside' then 'East Side Hatzalah'
         when 'crownheights' then 'Crown Heights Hatzalah' when 'statenisland' then 'Staten Island Hatzalah'
       end) then value else '[]'::jsonb end) from jsonb_each(b.data->'MEMBERS')));
  return json_build_object('rev', b.rev, 'data', d);
end $$;

-- A row he may not see comes as "gone" once it changes (it may have been his
-- to see before it moved), and not at all the first time.
create or replace function public.r_pull(p_token text, p_device text, p_since bigint)
returns json language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; s text[]; since bigint := coalesce(p_since, 0);
begin
  u := app.who(p_token, p_device);
  s := app.may_see(u);
  return json_build_object(
    'rev', (select coalesce(max(r),0) from (select max(rev) r from app.overlay
              union all select max(rev) from app.photos) x),
    'overlay', coalesce((select json_agg(json_build_object('k',k,'v',case when ok then v end,
         'gone',gone or not ok,'rev',rev) order by rev)
       from (select o.k, o.v, o.gone, o.rev, s is null or (not o.gone and app.row_ok(s, o.k, o.v)) ok
               from app.overlay o where o.rev > since) q
       where ok or (since > 0 and left(k,2) = 'a|') or (since > 0 and gone and app.row_ok(s, k, v))), '[]'::json),
    'photos', coalesce((select json_agg(json_build_object('id',id,'entryKey',case when ok then entry_key else '' end,
       'type',type,'created',created,'gone',gone or not ok,'rev',rev) order by rev)
       from (select p.*, app.key_ok(s, p.entry_key) ok from app.photos p where p.rev > since) q
       where ok or since > 0), '[]'::json));
end $$;

-- Rows he may not change are left as they are, and counted as refused.
create or replace function public.r_push(p_token text, p_device text, p_rows jsonb)
returns json language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; s text[]; r jsonb; n int := 0; no int := 0; g boolean; old app.overlay;
begin
  u := app.who(p_token, p_device);
  s := app.may_see(u);
  for r in select * from jsonb_array_elements(coalesce(p_rows,'[]'::jsonb)) loop
    if coalesce(left(r->>'k',2),'') not in ('e|','d|','a|','p|') then continue; end if;
    if not app.may_edit(u) then no := no + 1; continue; end if;
    g := coalesce((r->>'gone')::boolean, false);
    if s is not null then
      select * into old from app.overlay where k = r->>'k';
      if (found and not old.gone and not app.row_ok(s, old.k, old.v))
         or (not g and not app.row_ok(s, r->>'k', r->'v'))
         or (g and left(r->>'k',2) <> 'a|' and not app.row_ok(s, r->>'k', null)) then
        no := no + 1; continue;
      end if;
    end if;
    insert into app.overlay(k, v, gone, updated_by) values (r->>'k', r->'v', g, u.id)
    on conflict (k) do update set v = excluded.v, gone = excluded.gone,
      rev = nextval('app.rev_seq'), updated_at = now(), updated_by = u.id;
    n := n + 1;
  end loop;
  return json_build_object('saved', n, 'refused', no);
end $$;

create or replace function public.r_photo_put(p_token text, p_device text, p_id text,
  p_entry text, p_type text, p_data text, p_created bigint) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; s text[];
begin
  u := app.who(p_token, p_device);
  s := app.may_see(u);
  if not app.may_edit(u) or not app.key_ok(s, p_entry)
     or exists(select 1 from app.photos where id = p_id and not app.key_ok(s, entry_key)) then return; end if;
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
  return (select data from app.photos where id = p_id and not gone and app.key_ok(app.may_see(u), entry_key));
end $$;

create or replace function public.r_photo_del(p_token text, p_device text, p_id text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if not app.may_edit(u) then return; end if;
  update app.photos set gone = true, data = null, rev = nextval('app.rev_seq'),
    updated_at = now(), updated_by = u.id where id = p_id and app.key_ok(app.may_see(u), entry_key);
end $$;

-- ---------- founders ----------
create or replace function public.r_admin_users(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  return coalesce((select json_agg(json_build_object('id',u.id,'email',u.email,'name',u.name,
     'admin',u.is_admin,'active',u.active,'edit',app.may_edit(u),'scope',app.may_see(u),
     'phone',exists(select 1 from app.devices d where d.user_id = u.id),
     'phones',(select count(*) from app.devices d where d.user_id = u.id),
     'maxPhones',u.max_devices,
     'phoneLabel',(select string_agg(nullif(d.label,''), ', ' order by d.created_at)
                     from app.devices d where d.user_id = u.id),
     'waiting',u.invite_hash is not null,'lastSeen',u.last_seen) order by u.is_admin desc, lower(u.name), u.email)
     from app.users u), '[]'::json);
end $$;

-- What someone may do and see. An empty list is refused: that would be nothing.
create or replace function public.r_admin_perm(p_token text, p_device text, p_user uuid,
  p_edit boolean, p_scope text[]) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  if p_scope is not null and cardinality(p_scope) = 0 then raise exception 'empty_scope'; end if;
  update app.users set can_edit = coalesce(p_edit, false), scope = p_scope where id = p_user and not is_admin;
end $$;

-- A new person: what he may do is set with the code, else he may only see.
-- A new code for someone who is here leaves that as it is.
drop function if exists public.r_admin_invite(text, text, text, text);
create or replace function public.r_admin_invite(p_token text, p_device text, p_email text,
  p_name text, p_edit boolean default false, p_scope text[] default null) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare code text; e text := lower(trim(p_email));
begin
  perform app.admin(p_token, p_device);
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad_email'; end if;
  if p_scope is not null and cardinality(p_scope) = 0 then raise exception 'empty_scope'; end if;
  code := lpad((floor(random()*1000000))::int::text, 6, '0');
  insert into app.users(email, name, can_edit, scope, invite_hash, invite_expires)
    values (e, trim(coalesce(p_name,'')), coalesce(p_edit,false), p_scope,
      extensions.crypt(code, extensions.gen_salt('bf', 8)), now() + interval '14 days')
  on conflict (email) do update set
    name = case when trim(coalesce(p_name,'')) <> '' then trim(p_name) else app.users.name end,
    invite_hash = excluded.invite_hash, invite_expires = excluded.invite_expires,
    active = true, failed = 0, locked_until = null;
  return json_build_object('email', e, 'code', code);
end $$;

create or replace function public.r_admin_block(p_token text, p_device text, p_user uuid,
  p_active boolean) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  if exists(select 1 from app.users where id = p_user and is_admin) then raise exception 'founder'; end if;
  update app.users set active = p_active where id = p_user;
  if not p_active then update app.devices set token_hash = null where user_id = p_user; end if;
end $$;

-- Founders are set in the database only.
drop function if exists public.r_admin_set_admin(text, text, uuid, boolean);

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
