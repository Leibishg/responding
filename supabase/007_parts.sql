-- On the live server since 2026-12-24.
-- A phone behind a filter got the short answers but never the long ones: the list
-- was cut off on the way (r_base came back "Load failed" while the login worked).
-- r_part gives the same answer as r_base, r_pull or r_photo_get in small pieces.
-- Every piece asks who it is, like the function it speaks for.
-- Run after 006; safe to run again.
begin;
-- How far a phone got, to see where it stops. Two days are kept; no login, no content.
create table if not exists app.part_log(
  at timestamptz not null default now(),
  user_id uuid references app.users(id) on delete cascade,
  label text not null default '', what text not null, n int not null, from_at int not null, size int not null
);
alter table app.part_log enable row level security;
revoke all on app.part_log from public, anon, authenticated;

create or replace function public.r_part(p_token text, p_device text, p_what text, p_arg text, p_at int, p_size int) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare t text; b bytea; at int := greatest(coalesce(p_at, 0), 0); size int := least(greatest(coalesce(p_size, 0), 1000), 200000); d app.devices;
begin
  if p_what = 'r_photo_get' then
    t := public.r_photo_get(p_token, p_device, p_arg);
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
revoke all on function public.r_part(text,text,text,text,int,int) from public;
grant execute on function public.r_part(text,text,text,text,int,int) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
