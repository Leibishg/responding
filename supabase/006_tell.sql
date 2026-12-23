-- On the live server since 2026-12-23.
-- One person (app.users.told) gets a notification on his phone each time
-- someone else shares a contact, and when there is a login to check. The
-- notification itself is sent by the function in functions/tell; the two know
-- each other by a key that is in the vault here ('tell_key') and in the
-- function's secrets (TELL_KEY, next to VAPID_PUBLIC and VAPID_PRIVATE).
-- Run after 005; safe to run again.
begin;
create extension if not exists pg_net with schema extensions;
revoke usage on schema net from anon, authenticated;

alter table app.users add column if not exists told boolean not null default false;

create table if not exists app.share_log(
  id text primary key,                -- made on the phone: nothing counts twice
  at timestamptz not null default now(),
  user_id uuid not null references app.users(id) on delete cascade,
  entry text not null default '',
  what text not null default '',      -- "KY-1 · Name", as he saw it
  how text not null default '',       -- share | copy | card
  seen boolean not null default false
);
create index if not exists share_log_at on app.share_log(at desc);
alter table app.share_log enable row level security;
revoke all on app.share_log from public, anon, authenticated;

-- Where notifications go. Only while that device is logged in.
create table if not exists app.phones(
  user_id uuid not null, device_id text not null,
  sub jsonb not null,
  at timestamptz not null default now(),
  primary key (user_id, device_id),
  foreign key (user_id, device_id) references app.devices(user_id, device_id) on delete cascade
);
alter table app.phones enable row level security;
revoke all on app.phones from public, anon, authenticated;

create or replace function app.push(p_subs jsonb, p_title text, p_body text, p_open text, p_tag text) returns void
language plpgsql security definer set search_path = app, public as $$
begin
  if coalesce(jsonb_array_length(p_subs), 0) = 0 then return; end if;
  perform net.http_post(
    url := 'https://fwqqymoewjwtsxfdnxcf.supabase.co/functions/v1/tell',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-key', (select decrypted_secret from vault.decrypted_secrets where name = 'tell_key')),
    body := jsonb_build_object('subs', p_subs, 'title', p_title, 'body', p_body, 'open', p_open, 'tag', p_tag),
    timeout_milliseconds := 15000);
exception when others then null; -- a notification never stands in the way of anything
end $$;

create or replace function app.tell(p_title text, p_body text, p_open text, p_tag text) returns void
language sql security definer set search_path = app, public as $$
  select app.push((select jsonb_agg(p.sub) from app.phones p join app.users u on u.id = p.user_id
      join app.devices d on d.user_id = p.user_id and d.device_id = p.device_id
     where u.told and u.active and d.token_hash is not null), p_title, p_body, p_open, p_tag) $$;

-- This phone wants them (p_sub), or not any more (null). The first one comes right away.
create or replace function public.r_phone(p_token text, p_device text, p_sub jsonb) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; had jsonb;
begin
  u := app.who(p_token, p_device);
  if not u.told then raise exception 'not_admin'; end if;
  if p_sub is null or jsonb_typeof(p_sub) <> 'object' then
    delete from app.phones where user_id = u.id and device_id = p_device;
    return;
  end if;
  if coalesce(p_sub->>'endpoint', '') !~ '^https://' or p_sub->'keys'->>'p256dh' is null or p_sub->'keys'->>'auth' is null
    or length(p_sub::text) > 2000 then raise exception 'bad_row'; end if;
  select sub into had from app.phones where user_id = u.id and device_id = p_device;
  insert into app.phones(user_id, device_id, sub) values (u.id, p_device, p_sub)
    on conflict (user_id, device_id) do update set sub = excluded.sub, at = now();
  if had is null then
    perform app.push(jsonb_build_array(p_sub), 'Notifications are on', 'You''ll hear when someone shares a contact.', '', 'on');
  end if;
end $$;

-- What was shared on this phone: [{id, k: entry, t: words, how, at: ms}]. With no
-- internet the phone keeps it and sends it later.
create or replace function public.r_shared(p_token text, p_device text, p_rows jsonb) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; n int; w text; first text; who text;
begin
  u := app.who(p_token, p_device);
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 60 then raise exception 'bad_row'; end if;
  if (select count(*) from app.share_log where user_id = u.id and at > now() - interval '1 hour') > 200 then return; end if;
  with new as (
    insert into app.share_log(id, at, user_id, entry, what, how, seen)
    select left(r->>'id', 60), least(now(), greatest(now() - interval '60 days', to_timestamp(coalesce((r->>'at')::numeric, 0) / 1000))),
      u.id, left(coalesce(r->>'k', ''), 160), left(coalesce(r->>'t', ''), 160), left(coalesce(r->>'how', ''), 12), u.told
      from jsonb_array_elements(p_rows) r where coalesce(r->>'id', '') <> ''
    on conflict (id) do nothing returning id, what)
  select count(*), string_agg(what, ', '), min(id) into n, w, first from new;
  delete from app.share_log where at < now() - interval '1 year';
  if n = 0 or u.told then return; end if;
  who := coalesce(nullif(u.name, ''), u.email);
  perform app.tell(who || case when n = 1 then ' shared a contact' else ' shared ' || n || ' contacts' end, left(w, 300), 'shares', first);
end $$;

-- The last ones, the newest first. p_seen: he looked at them.
create or replace function public.r_shares(p_token text, p_device text, p_seen boolean default false) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; o json;
begin
  u := app.who(p_token, p_device);
  if not u.told then raise exception 'not_admin'; end if;
  select coalesce(json_agg(x), '[]'::json) into o from (select json_build_object('id', l.id, 'at', l.at,
      'who', coalesce(nullif(p.name, ''), p.email), 'me', p.id = u.id, 'k', l.entry, 't', l.what, 'how', l.how, 'new', not l.seen) x
    from app.share_log l join app.users p on p.id = l.user_id order by l.at desc limit 60) t;
  if p_seen then update app.share_log set seen = true where not seen; end if;
  return o;
end $$;

-- 003 and 004 made these two. New here: he is told, and a browser that a
-- program drives says so in its label.
create or replace function app.note_login(p_kind text, p_user uuid, p_email text, p_label text, p_device text) returns void
language plpgsql security definer set search_path = app, public as $$
declare c text := app.program(); m text := app.dev_mark(p_device); e text := left(coalesce(p_email,''), 120); r bigint; k int; who text;
begin
  if p_kind = 'program' and c = '' then c := 'automated browser'; end if;
  select coalesce(nullif(u.name, ''), e) into who from app.users u where u.id = p_user;
  who := coalesce(who, e);
  select id into r from app.login_log where kind = p_kind and user_id is not distinct from p_user and email = e
     and client = c and (p_kind in ('wrong','unknown') or dev = m) and last_at > now() - interval '1 day' order by id desc limit 1;
  if r is not null then
    -- a program that keeps asking: once every 5 minutes is enough
    update app.login_log set times = times + 1, last_at = now(),
        seen_by = case when p_kind = 'program' then seen_by else '{}' end
      where id = r and (p_kind <> 'program' or last_at < now() - interval '5 minutes') returning times into k;
    if p_kind = 'wrong' and k = 3 then perform app.tell('Wrong password, 3 times', who, 'logins', 'login-' || r); end if;
    return;
  end if;
  if p_kind = 'unknown' and (select count(*) from app.login_log where kind = 'unknown' and at > now() - interval '1 day') >= 30 then return; end if;
  delete from app.login_log where last_at < now() - interval '120 days';
  insert into app.login_log(kind, user_id, email, label, dev, client, country)
    values (p_kind, p_user, e, left(coalesce(p_label,''), 120), m, c, left(app.header('cf-ipcountry'), 4)) returning id into r;
  if p_kind <> 'wrong' then
    perform app.tell(case p_kind when 'program' then 'An AI or a program is using a login' when 'new' then 'Login on a new device'
      when 'full' then 'Tried to log in on one more device' else 'Someone tried to log in' end,
      who || case when p_kind = 'unknown' then ' is not in the app' else '' end, 'logins', 'login-' || r);
  end if;
exception when others then null; -- the log never stands in the way of a login
end $$;

create or replace function public.r_me(p_token text, p_device text, p_label text default null) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; o jsonb;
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
  return o::json;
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
