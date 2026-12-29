-- A picture can be shared out of the app too, one at a time (sharePicture in src/app.html). It goes the same
-- way as a contact: app.share_log, how = 'photo'. New here: the notification says which of the two it was.
create or replace function public.r_shared(p_token text, p_device text, p_rows jsonb) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; n int; pics int; w text; first text; who text;
begin
  u := app.who(p_token, p_device);
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 60 then raise exception 'bad_row'; end if;
  if (select count(*) from app.share_log where user_id = u.id and at > now() - interval '1 hour') > 200 then return; end if;
  with new as (
    insert into app.share_log(id, at, user_id, entry, what, how, seen)
    select left(r->>'id', 60), least(now(), greatest(now() - interval '60 days', to_timestamp(coalesce((r->>'at')::numeric, 0) / 1000))),
      u.id, left(coalesce(r->>'k', ''), 160), left(coalesce(r->>'t', ''), 160), left(coalesce(r->>'how', ''), 12), u.told
      from jsonb_array_elements(p_rows) r where coalesce(r->>'id', '') <> ''
    on conflict (id) do nothing returning id, what, how)
  select count(*), count(*) filter (where how = 'photo'), string_agg(what, ', '), min(id) into n, pics, w, first from new;
  delete from app.share_log where at < now() - interval '1 year';
  if n = 0 or u.told then return; end if;
  who := coalesce(nullif(u.name, ''), u.email);
  perform app.tell(who || case when n = 1 then case when pics = 1 then ' shared a picture' else ' shared a contact' end
    else ' shared ' || n || case pics when 0 then ' contacts' when n then ' pictures' else ' contacts and pictures' end end, left(w, 300), 'shares', first);
end $$;
