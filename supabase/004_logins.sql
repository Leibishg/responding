-- On the live server since 2026-12-23.
-- Who logged in from where. Founders are told in the app about: a new device,
-- wrong passwords, an email that is not in the app, a login on too many
-- devices, and anything that is not the app itself (a script, a bot, an AI
-- tool). Nobody is logged out by it: no device and no token is touched.
-- Run after 003; safe to run again.
begin;
create table if not exists app.login_log(
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  last_at timestamptz not null default now(),
  times int not null default 1,
  kind text not null,                 -- new | wrong | unknown | full | program
  user_id uuid references app.users(id) on delete cascade,
  email text not null default '',
  label text not null default '',
  dev text not null default '',       -- a mark of the device, not its id
  client text not null default '',    -- the program's own name for itself
  country text not null default '',
  seen_by uuid[] not null default '{}'
);
alter table app.login_log enable row level security;
revoke all on app.login_log from public, anon, authenticated;
create index if not exists login_log_last on app.login_log(last_at desc);

create or replace function app.header(p_name text) returns text
language plpgsql stable set search_path = app as $$
begin
  return coalesce(nullif(current_setting('request.headers', true), '')::json->>p_name, '');
exception when others then return '';
end $$;

create or replace function app.dev_mark(p_device text) returns text
language sql immutable set search_path = app as $$ select left(md5(coalesce(p_device,'')), 12) $$;

-- Not the app: no browser, or a browser on another page. '' when it is the app.
create or replace function app.program() returns text
language plpgsql stable set search_path = app as $$
declare ua text := app.header('user-agent'); o text := app.header('origin');
begin
  if nullif(current_setting('request.headers', true), '') is null then return ''; end if;
  if o = 'https://leibishg.github.io' and ua like 'Mozilla/%'
     and ua !~* '(headless|[^u]bot|gpt|openai|claude|anthropic|perplexity|gemini|copilot|python|curl|node|playwright|puppeteer|selenium)'
    then return ''; end if;
  return left(coalesce(nullif(ua, ''), 'no name'), 160);
end $$;

-- One line; the same thing again within a day only counts up.
create or replace function app.note_login(p_kind text, p_user uuid, p_email text, p_label text, p_device text) returns void
language plpgsql security definer set search_path = app, public as $$
declare c text := app.program(); m text := app.dev_mark(p_device); e text := left(coalesce(p_email,''), 120); r bigint;
begin
  select id into r from app.login_log where kind = p_kind and user_id is not distinct from p_user and email = e
     and client = c and (p_kind in ('wrong','unknown') or dev = m) and last_at > now() - interval '1 day' order by id desc limit 1;
  if r is not null then
    -- a program that keeps asking: once every 5 minutes is enough
    update app.login_log set times = times + 1, last_at = now(),
        seen_by = case when p_kind = 'program' then seen_by else '{}' end
      where id = r and (p_kind <> 'program' or last_at < now() - interval '5 minutes');
    return;
  end if;
  if p_kind = 'unknown' and (select count(*) from app.login_log where kind = 'unknown' and at > now() - interval '1 day') >= 30 then return; end if;
  delete from app.login_log where last_at < now() - interval '120 days';
  insert into app.login_log(kind, user_id, email, label, dev, client, country)
    values (p_kind, p_user, e, left(coalesce(p_label,''), 120), m, c, left(app.header('cf-ipcountry'), 4));
exception when others then null; -- the log never stands in the way of a login
end $$;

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
  if app.program() <> '' then perform app.note_login('program', u.id, u.email, d.label, p_device); end if;
  return u;
end $$;

-- null: the login is already on as many devices as it may be
create or replace function app.claim_device(p_user uuid, p_device text, p_label text) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare t text := app.new_token(); lim int; n int; e text;
begin
  if coalesce(p_device,'') = '' then raise exception 'no_device'; end if;
  update app.devices set token_hash = app.sha(t), last_seen = now(),
      label = coalesce(nullif(left(p_label, 120), ''), label)
   where user_id = p_user and device_id = p_device;
  if found then return t; end if;
  select max_devices, email into lim, e from app.users where id = p_user;
  select count(*) into n from app.devices where user_id = p_user;
  if n >= coalesce(lim, 3) then
    perform app.note_login('full', p_user, e, p_label, p_device);
    return null;
  end if;
  insert into app.devices(user_id, device_id, label, token_hash, last_seen)
    values (p_user, p_device, left(coalesce(p_label,''), 120), app.sha(t), now());
  perform app.note_login('new', p_user, e, p_label, p_device);
  return t;
end $$;

-- Every refusal is an answer, not an error: an error would undo its line in the log.
create or replace function public.r_login(p_email text, p_password text, p_device text, p_label text default ''::text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; t text;
begin
  select * into u from app.users where email = lower(trim(p_email)) and active;
  if not found or u.pw_hash is null then
    perform app.note_login(case when u.id is null then 'unknown' else 'wrong' end, u.id, lower(trim(p_email)), p_label, p_device);
    return json_build_object('error', 'bad_login');
  end if;
  if u.locked_until > now() then return json_build_object('error', 'locked'); end if;
  if u.pw_hash <> extensions.crypt(coalesce(p_password,''), u.pw_hash) then
    update app.users set failed = failed + 1,
      locked_until = case when failed + 1 >= 8 then now() + interval '15 minutes' end
     where id = u.id;
    perform app.note_login('wrong', u.id, u.email, p_label, p_device);
    return json_build_object('error', 'bad_login');
  end if;
  t := app.claim_device(u.id, p_device, p_label);
  if t is null then return json_build_object('error', 'too_many_devices'); end if;
  if app.program() <> '' then perform app.note_login('program', u.id, u.email, p_label, p_device); end if;
  update app.users set failed = 0, locked_until = null, last_seen = now() where id = u.id;
  return (app.account(u) || jsonb_build_object('token', t))::json;
end $$;

create or replace function public.r_first_login(p_email text, p_code text, p_password text, p_device text, p_label text default ''::text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; t text;
begin
  select * into u from app.users where email = lower(trim(p_email)) and active;
  if not found or u.invite_hash is null then
    perform app.note_login(case when u.id is null then 'unknown' else 'wrong' end, u.id, lower(trim(p_email)), p_label, p_device);
    return json_build_object('error', 'bad_code');
  end if;
  if u.locked_until > now() then return json_build_object('error', 'locked'); end if;
  if u.invite_expires < now() then return json_build_object('error', 'code_expired'); end if;
  if u.invite_hash <> extensions.crypt(trim(p_code), u.invite_hash) then
    update app.users set failed = failed + 1,
      locked_until = case when failed + 1 >= 8 then now() + interval '15 minutes' end
     where id = u.id;
    perform app.note_login('wrong', u.id, u.email, p_label, p_device);
    return json_build_object('error', 'bad_code');
  end if;
  if length(coalesce(p_password,'')) < 6 then return json_build_object('error', 'short_password'); end if;
  t := app.claim_device(u.id, p_device, p_label);
  if t is null then return json_build_object('error', 'too_many_devices'); end if;
  if app.program() <> '' then perform app.note_login('program', u.id, u.email, p_label, p_device); end if;
  update app.users set pw_hash = extensions.crypt(p_password, extensions.gen_salt('bf', 10)),
    invite_hash = null, invite_expires = null, failed = 0, locked_until = null, last_seen = now()
   where id = u.id;
  return (app.account(u) || jsonb_build_object('token', t))::json;
end $$;

-- What a founder has not seen yet. Not his own login on the phone in his hand,
-- and not somebody who mistyped his password once or twice.
create or replace function app.log_news(p_admin uuid, p_device text) returns setof app.login_log
language sql stable security definer set search_path = app, extensions, public as $$
  select l.* from app.login_log l
   where not p_admin = any(l.seen_by) and (l.kind <> 'wrong' or l.times >= 3)
     and not (l.kind in ('new','wrong') and l.user_id is not distinct from p_admin and l.dev = app.dev_mark(p_device))
$$;

-- The phone says what it is each time the app opens, so the list stays right.
-- A founder hears how many logins he has not seen yet.
drop function if exists public.r_me(text, text);
create or replace function public.r_me(p_token text, p_device text, p_label text default null) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if nullif(p_label, '') is not null then
    update app.devices set label = left(p_label, 120) where user_id = u.id and device_id = p_device;
  end if;
  if not u.is_admin then return app.account(u)::json; end if;
  return (app.account(u) || jsonb_build_object('logins', (select count(*) from app.log_news(u.id, p_device))))::json;
end $$;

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
     'devices',coalesce((select json_agg(json_build_object('id',app.dev_mark(d.device_id),'label',d.label,
          'in',d.token_hash is not null,'since',d.created_at,'seen',d.last_seen,
          'here',d.device_id = p_device) order by d.last_seen desc nulls last)
        from app.devices d where d.user_id = u.id), '[]'::json),
     'waiting',u.invite_hash is not null,'lastSeen',u.last_seen) order by u.is_admin desc, lower(u.name), u.email)
     from app.users u), '[]'::json);
end $$;

-- p_which: one device; without it all of them.
drop function if exists public.r_admin_release(text, text, uuid);
create or replace function public.r_admin_release(p_token text, p_device text, p_user uuid, p_which text default null) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  delete from app.devices where user_id = p_user and (p_which is null or app.dev_mark(device_id) = p_which);
end $$;

-- user and dev only while that phone is logged in: then he can log it out right there.
create or replace function public.r_admin_logins(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare a app.users;
begin
  a := app.admin(p_token, p_device);
  return coalesce((select json_agg(x) from (select json_build_object('id',l.id,'last',l.last_at,'times',l.times,
      'kind',l.kind,'name',coalesce(nullif(u.name,''), l.email),'email',l.email,'label',l.label,'client',l.client,'country',l.country,
      'user',d.user_id,'dev',case when d.user_id is not null then l.dev end) x
    from app.log_news(a.id, p_device) l left join app.users u on u.id = l.user_id
      left join app.devices d on d.user_id = l.user_id and app.dev_mark(d.device_id) = l.dev and d.token_hash is not null and d.device_id <> p_device
    order by l.last_at desc limit 40) t), '[]'::json);
end $$;

create or replace function public.r_admin_logins_ok(p_token text, p_device text, p_ids bigint[]) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare a app.users;
begin
  a := app.admin(p_token, p_device);
  update app.login_log set seen_by = array_append(seen_by, a.id) where id = any(p_ids) and not a.id = any(seen_by);
end $$;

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
notify pgrst, 'reload schema';
commit;
