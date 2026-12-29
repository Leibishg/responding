-- "Removed pictures" (Pictures, Clean up): the two who run the app see what was taken out, the newest first, and
-- the app puts one back like any picture that is added. What is kept, and for how long: see 013.
-- r_photo_went: [id, whose it was, type, when it was made, when it went, what was known about it,
-- why], both times in ms.
-- A picture that is there again is not in it.
-- r_photo_get: "was:<id>" is the kept one, only for those two.
-- r_part: the list in small pieces too. Run after 016; safe to run again.
-- On the live server since 2026-12-29.
begin;
create or replace function public.r_photo_get(p_token text, p_device text, p_id text) returns text
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if starts_with(p_id, 'was:') then
    return (select b.data from app.photos_bin b where u.is_admin and b.id = substr(p_id, 5) and b.data is not null order by b.binned_at desc limit 1);
  end if;
  return (select data from app.photos where id = p_id and not gone and app.key_ok(app.may_see(u), entry_key));
end $$;

create or replace function public.r_photo_went(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  return coalesce((
    select json_agg(json_build_array(b.id, b.entry_key, b.type, b.created, floor(extract(epoch from b.binned_at) * 1000)::bigint, m.v, b.why) order by b.binned_at desc, b.id)
      from (select distinct on (x.id) x.id, x.entry_key, x.type, x.created, x.binned_at, x.why from app.photos_bin x
             where x.data is not null and not x.gone order by x.id, x.binned_at desc) b
      left join lateral (select w.v from app.overlay_was w where w.k = 'a|pic-' || b.id and not w.gone order by w.n desc limit 1) m on true
     where not exists (select 1 from app.photos p where p.id = b.id and not p.gone)), '[]'::json);
end $$;
revoke all on function public.r_photo_went(text, text) from public;
grant execute on function public.r_photo_went(text, text) to anon, authenticated;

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
  elsif p_what = 'r_photo_went' then t := public.r_photo_went(p_token, p_device)::text;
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
