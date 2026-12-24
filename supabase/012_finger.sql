-- Logging in with the finger, the face, or the phone's own PIN or pattern.
-- The phone makes a pair of keys for the app (a passkey) and keeps the secret one to itself;
-- only the public one comes here. To log in, the phone first checks that it is him, and then
-- signs a question of ours that is good for one answer. So nothing is kept here that could be
-- taken and used to log in. The password goes on working as before, and the tables of the
-- logins stay as they are: nobody is logged out by this.
-- Run after 011; safe to run again.
begin;
create table if not exists app.user_keys(
  id text primary key,                -- the phone's name for the key
  user_id uuid not null references app.users(id) on delete cascade,
  device_id text not null default '',  -- the phone that made it, or used it last
  alg int not null,                   -- -7: ECDSA on P-256, -257: RSA of 2048 bits, both with SHA-256
  pub bytea not null,                 -- SubjectPublicKeyInfo
  uses bigint not null default 0,     -- the phone's own count, where it counts
  at timestamptz not null default now(),
  used_at timestamptz
);
alter table app.user_keys add column if not exists device_id text not null default '';
create index if not exists user_keys_user on app.user_keys(user_id);
-- Our questions are not kept, anybody may ask for one: they are sealed with this, which is made
-- right here and never leaves the server. Only what was answered is kept, till it is too old.
create table if not exists app.key_seal(one boolean primary key default true check (one), s bytea not null default extensions.gen_random_bytes(32));
insert into app.key_seal default values on conflict do nothing;
create table if not exists app.key_done(ask bytea primary key, at timestamptz not null default now());
drop table if exists app.key_asks;
alter table app.user_keys enable row level security;
alter table app.key_seal enable row level security;
alter table app.key_done enable row level security;
revoke all on app.user_keys, app.key_seal, app.key_done from public, anon, authenticated;

-- ---------- a signature, checked right here ----------
-- Everything in these is public, so it does not matter that the time they take depends on it.
create or replace function app.big(b bytea) returns numeric
language plpgsql immutable strict as $$
declare n numeric := 0;
begin
  for i in 0 .. length(b) - 1 loop n := n * 256 + get_byte(b, i); end loop;
  return n;
end $$;

-- b^e mod m
create or replace function app.pow_mod(b numeric, e numeric, m numeric) returns numeric
language plpgsql immutable strict as $$
declare r numeric := 1; x numeric := mod(mod(b, m) + m, m); n numeric := e;
begin
  while n > 0 loop
    if mod(n, 2) = 1 then r := mod(r * x, m); end if;
    x := mod(x * x, m); n := div(n, 2);
  end loop;
  return r;
end $$;

create or replace function app.p256_on(x numeric, y numeric) returns boolean
language sql immutable strict as $$
  select x >= 0 and y >= 0 and x < p and y < p
     and mod(y * y - x * x * x + 3 * x - 41058363725152142129326129780047268409114441015993725554835256314039467401291, p) = 0
    from (select 115792089210356248762697446949407573530086143415290314195533631308867097853951::numeric as p) q
$$;

-- Twice a point; x/z^2 and y/z^3 are its coordinates, z = 0 is the point at infinity.
create or replace function app.p256_twice(x numeric, y numeric, z numeric) returns numeric[]
language plpgsql immutable strict as $$
declare
  p constant numeric := 115792089210356248762697446949407573530086143415290314195533631308867097853951;
  d numeric; g numeric; b numeric; a numeric; x2 numeric;
begin
  d := mod(z * z, p); g := mod(y * y, p); b := mod(x * g, p);
  a := mod(3 * (x - d) * (x + d), p);
  x2 := mod(a * a - 8 * b, p);
  return array[x2, mod(a * (4 * b - x2) - 8 * g * g, p), mod((y + z) * (y + z) - g - d, p)];
end $$;

-- ECDSA on P-256 (FIPS 186-5, 6.4.2): the public key qx, qy; h, the hash of what was signed; r and s.
create or replace function app.p256_ok(qx numeric, qy numeric, h numeric, r numeric, s numeric) returns boolean
language plpgsql immutable strict as $$
declare
  p constant numeric := 115792089210356248762697446949407573530086143415290314195533631308867097853951;
  n constant numeric := 115792089210356248762697446949407573529996955224135760342422259061068512044369;
  gx constant numeric := 48439561293906451759052585252797914202762949526041747995844080717082404635286;
  gy constant numeric := 36134250956749795798585127919587881956611106672985015071877198253568414405109;
  w numeric; u numeric; v numeric; ub boolean[]; vb boolean[]; t numeric[];
  x numeric := 0; y numeric := 1; z numeric := 0;
  px numeric; py numeric; zz numeric; hh numeric; rr numeric; h2 numeric; h3 numeric; c numeric;
begin
  if r < 1 or r >= n or s < 1 or s >= n or not app.p256_on(qx, qy) then return false; end if;
  w := app.pow_mod(s, n - 2, n);
  u := mod(h * w, n); v := mod(r * w, n);
  for i in 1 .. 256 loop
    ub[i] := mod(u, 2) = 1; vb[i] := mod(v, 2) = 1;
    u := div(u, 2); v := div(v, 2);
  end loop;
  -- u times G and v times Q, bit by bit from the top
  for i in reverse 256 .. 1 loop
    if z <> 0 then t := app.p256_twice(x, y, z); x := t[1]; y := t[2]; z := t[3]; end if;
    for k in 1 .. 2 loop
      if k = 1 then
        if not ub[i] then continue; end if;
        px := gx; py := gy;
      else
        if not vb[i] then continue; end if;
        px := qx; py := qy;
      end if;
      if z = 0 then x := px; y := py; z := 1; continue; end if;
      zz := mod(z * z, p);
      hh := mod(px * zz - x, p);
      rr := mod(mod(py * zz, p) * z - y, p);
      if hh = 0 then
        -- the same point, or the one across from it
        if rr = 0 then t := app.p256_twice(px, py, 1); x := t[1]; y := t[2]; z := t[3]; else z := 0; end if;
        continue;
      end if;
      h2 := mod(hh * hh, p); h3 := mod(h2 * hh, p); c := mod(x * h2, p);
      x := mod(rr * rr - h3 - 2 * c, p);
      y := mod(rr * (c - x) - y * h3, p);
      z := mod(z * hh, p);
    end loop;
  end loop;
  if z = 0 then return false; end if;
  w := app.pow_mod(z, p - 2, p);
  x := mod(mod(x * w, p) * w, p);
  return mod(mod(x + p, p), n) = r;
end $$;

-- A public key that this can check: ECDSA on P-256 or RSA of 2048 bits, as the phones write it.
create or replace function app.key_known(p_alg int, k bytea) returns boolean
language sql immutable strict as $$
  select case p_alg
    when -7 then length(k) = 91 and substring(k from 1 for 27) = '\x3059301306072a8648ce3d020106082a8648ce3d03010703420004'::bytea
      and app.p256_on(app.big(substring(k from 28 for 32)), app.big(substring(k from 60 for 32)))
    when -257 then length(k) = 294 and substring(k from 1 for 33) = '\x30820122300d06092a864886f70d01010105000382010f003082010a0282010100'::bytea
      and get_byte(k, 33) >= 128 and get_byte(k, 288) % 2 = 1 and substring(k from 290) = '\x0203010001'::bytea
    else false end
$$;

-- Did this key sign this?
create or replace function app.signed(p_alg int, k bytea, d bytea, s bytea) returns boolean
language plpgsql immutable strict as $$
declare h bytea := sha256(d); a int; b int; n numeric;
begin
  if not app.key_known(p_alg, k) then return false; end if;
  if p_alg = -257 then
    n := app.big(substring(k from 34 for 256));
    if length(s) <> 256 or app.big(s) >= n then return false; end if;
    return app.pow_mod(app.big(s), 65537, n)
      = app.big(decode('0001' || repeat('ff', 202) || '003031300d060960864801650304020105000420', 'hex') || h);
  end if;
  -- two whole numbers, one after the other (DER)
  if length(s) < 8 or length(s) > 72 or get_byte(s, 0) <> 48 or get_byte(s, 1) <> length(s) - 2 or get_byte(s, 2) <> 2 then return false; end if;
  a := get_byte(s, 3);
  if a < 1 or a > 33 or length(s) < a + 7 or get_byte(s, 4 + a) <> 2 then return false; end if;
  b := get_byte(s, 5 + a);
  if b < 1 or b > 33 or length(s) <> 6 + a + b or get_byte(s, 4) >= 128 or get_byte(s, 6 + a) >= 128
     or a > 1 and get_byte(s, 4) = 0 and get_byte(s, 5) < 128 or b > 1 and get_byte(s, 6 + a) = 0 and get_byte(s, 7 + a) < 128 then return false; end if;
  return app.p256_ok(app.big(substring(k from 28 for 32)), app.big(substring(k from 60 for 32)), app.big(h),
    app.big(substring(s from 5 for a)), app.big(substring(s from 7 + a for b)));
exception when others then return false; -- what cannot be read is no signature
end $$;

create or replace function app.from64(t text) returns bytea
language sql immutable strict as $$
  select decode(translate(t, '-_', '+/') || repeat('=', (4 - length(t) % 4) % 4), 'base64')
$$;

-- ---------- what the app asks ----------
create or replace function app.sealed(b bytea) returns bytea
language sql stable set search_path = app, extensions as $$
  select b || substring(extensions.hmac(b, (select s from app.key_seal), 'sha256') from 1 for 16)
$$;

-- A new question: the time, something new, and our seal. It is good for ten minutes, and for one answer.
create or replace function public.r_key_ask() returns text
language sql volatile security definer set search_path = app, extensions, public as $$
  select translate(encode(app.sealed(int8send(extract(epoch from now())::bigint) || extensions.gen_random_bytes(8)), 'base64'), '+/=', '-_')
$$;

-- He is logged in, and his phone made a key: from now on it opens his login too.
create or replace function public.r_key_add(p_token text, p_device text, p_id text, p_alg int, p_pub text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; k bytea;
begin
  u := app.who(p_token, p_device);
  begin k := app.from64(p_pub); exception when others then raise exception 'bad_key'; end;
  if coalesce(p_id, '') !~ '^[A-Za-z0-9_-]+$' or length(p_id) not between 16 and 1400 or not coalesce(app.key_known(p_alg, k), false) then raise exception 'bad_key'; end if;
  insert into app.user_keys(id, user_id, alg, pub) values (p_id, u.id, p_alg, k)
    on conflict (id) do nothing;
  update app.user_keys set device_id = p_device where id = p_id and user_id = u.id and pub = k;
  if not found then raise exception 'bad_key'; end if;
  -- ten of them are enough
  delete from app.user_keys where user_id = u.id and id not in
    (select id from app.user_keys where user_id = u.id order by coalesce(used_at, at) desc, id limit 10);
end $$;

-- He does not want it any more
create or replace function public.r_key_del(p_token text, p_device text, p_id text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  delete from app.user_keys where id = p_id and user_id = u.id;
end $$;

-- The phone checked him and signed our question (WebAuthn, 7.2). From here on it is r_login.
create or replace function public.r_key_login(p_id text, p_auth text, p_client text, p_sig text, p_device text, p_label text default '') returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare k app.user_keys; u app.users; a bytea; c bytea; s bytea; q bytea; j jsonb; n bigint; t text;
begin
  select * into k from app.user_keys where id = p_id;
  select * into u from app.users where id = k.user_id and active;
  if u.id is null then return json_build_object('error', 'no_key'); end if;
  begin
    a := app.from64(p_auth); c := app.from64(p_client); s := app.from64(p_sig);
    j := convert_from(c, 'UTF8')::jsonb; q := app.from64(j->>'challenge');
  exception when others then return json_build_object('error', 'bad_key'); end;
  if coalesce(length(a), 0) < 37 then return json_build_object('error', 'bad_key'); end if;
  if coalesce(length(q), 0) <> 32 or q <> app.sealed(substring(q from 1 for 16))
     or app.big(substring(q from 1 for 8)) < extract(epoch from now()) - 600 then return json_build_object('error', 'try_again'); end if;
  -- a yes for this app and no other, and the phone says that it looked who he is
  if j->>'type' is distinct from 'webauthn.get' or j->>'origin' is distinct from 'https://leibishg.github.io'
     or coalesce(j->>'crossOrigin', 'false') <> 'false' or substring(a from 1 for 32) <> sha256('leibishg.github.io'::bytea) or get_byte(a, 32) & 5 <> 5
     or not coalesce(app.signed(k.alg, k.pub, a || sha256(c), s), false) then
    perform app.note_login('wrong', u.id, u.email, p_label, p_device);
    return json_build_object('error', 'bad_key');
  end if;
  delete from app.key_done where at < now() - interval '10 minutes';
  insert into app.key_done(ask) values (q) on conflict do nothing;
  if not found then return json_build_object('error', 'try_again'); end if;
  -- a phone that counts never comes with an older number, only a copy of its key would
  n := app.big(substring(a from 34 for 4));
  if (n > 0 or k.uses > 0) and n <= k.uses then
    perform app.note_login('wrong', u.id, u.email, p_label, p_device);
    return json_build_object('error', 'bad_key');
  end if;
  update app.user_keys set uses = n, used_at = now(), device_id = coalesce(p_device, '') where id = k.id;
  t := app.claim_device(u.id, p_device, p_label);
  if t is null then return json_build_object('error', 'too_many_devices'); end if;
  if app.program() <> '' then perform app.note_login('program', u.id, u.email, p_label, p_device); end if;
  update app.users set failed = 0, locked_until = null, last_seen = now() where id = u.id;
  return (app.account(u) || jsonb_build_object('token', t))::json;
end $$;

-- The first login with a new code, as in 004. A new password: the keys from before it open nothing any more.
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
  delete from app.user_keys where user_id = u.id;
  return (app.account(u) || jsonb_build_object('token', t))::json;
end $$;

-- A phone that the founder logs out needs the password again, not the finger. A login that was
-- not him (005): the password stops, and so do all the keys.
create or replace function public.r_admin_release(p_token text, p_device text, p_user uuid,
  p_which text default null, p_stop boolean default false) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  delete from app.devices where user_id = p_user and (p_which is null or app.dev_mark(device_id) = p_which);
  delete from app.user_keys where user_id = p_user and (p_stop or p_which is null or app.dev_mark(device_id) = p_which);
  if p_stop then update app.users set pw_hash = null where id = p_user; end if;
end $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('r_key_ask', 'r_key_add', 'r_key_del', 'r_key_login', 'r_first_login', 'r_admin_release') loop
    execute format('revoke all on function %s from public', f.sig);
    execute format('grant execute on function %s to anon, authenticated', f.sig);
  end loop;
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'app' and p.proname in ('big', 'pow_mod', 'p256_on', 'p256_twice', 'p256_ok', 'key_known', 'signed', 'from64', 'sealed') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
notify pgrst, 'reload schema';
commit;
