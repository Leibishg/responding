-- A login that was not him: the founder logs that device out, and the password
-- stops working, so it cannot come back with it. His own devices stay logged
-- in; for the next one he needs a new code.
-- p_which: one device; without it all of them. p_stop: the password too.
drop function if exists public.r_admin_release(text, text, uuid, text);
create or replace function public.r_admin_release(p_token text, p_device text, p_user uuid,
  p_which text default null, p_stop boolean default false) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
begin
  perform app.admin(p_token, p_device);
  delete from app.devices where user_id = p_user and (p_which is null or app.dev_mark(device_id) = p_which);
  if p_stop then update app.users set pw_hash = null where id = p_user; end if;
end $$;
revoke all on function public.r_admin_release(text, text, uuid, text, boolean) from public;
grant execute on function public.r_admin_release(text, text, uuid, text, boolean) to anon, authenticated;
notify pgrst, 'reload schema';
