-- With a picture out of the Share list of an iPhone comes the unit number, when he typed one there.
-- Run after 014; safe to run again.
begin;
alter table app.share_wait add column if not exists unit text;

-- As in 014_share.sql, and: x-share-unit is what he typed (base64, it may be Hebrew). The same picture once more,
-- now with a number: the number goes to the one that is here. Words (text/plain) are not kept. The answer is
-- how many wait for him, and how many of them came with this number.
create or replace function public.r_share_put(bytea) returns json
language plpgsql security definer set search_path = app, extensions, public set statement_timeout = '20s' as $$
declare u app.users; n int; h json := current_setting('request.headers', true)::json; k text := coalesce(h->>'x-share-key', ''); what text := coalesce(h->>'x-share-type', ''); w text; same bigint;
begin
  if k ~ '^[0-9a-f]{32}$' then select * into u from app.users x where x.active and app.may_edit(x) and app.share_key(x.id) = k; end if;
  if u.id is null then return json_build_object('error', 'link'); end if;
  w := nullif(trim(left(convert_from(decode(coalesce(h->>'x-share-unit', ''), 'base64'), 'UTF8'), 60)), '');
  if what <> 'text/plain' then
    if what !~ '^(image|video)/[a-z0-9]+$' then return json_build_object('error', 'type'); end if;
    if coalesce(octet_length($1), 0) not between 100 and 10000000 then return json_build_object('error', 'big'); end if;
    delete from app.share_wait where at < now() - interval '30 days';
  end if;
  perform pg_advisory_xact_lock(hashtext('share|' || u.id));
  select count(*) into n from app.share_wait where user_id = u.id;
  if what <> 'text/plain' then
    -- sent once more, because the answer got lost: it is there already
    select id into same from app.share_wait where user_id = u.id and octet_length(data) = octet_length($1) and data = $1 limit 1;
    if same is not null then
      update app.share_wait set unit = w where id = same and w is not null;
    elsif n >= 60 or (select sum(octet_length(data)) from app.share_wait) > 100000000 then
      return json_build_object('error', 'full', 'n', n);
    else
      insert into app.share_wait(user_id, type, data, unit) values (u.id, what, $1, w);
      n := n + 1;
    end if;
  end if;
  return json_build_object('n', n, 'of', (select count(*) from app.share_wait where user_id = u.id and unit = w));
end $$;

-- r_me also says what was typed with them: {"12": "C-55"}. The rest is as in 014_share.sql.
create or replace function public.r_me(p_token text, p_device text, p_label text default null) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; o jsonb; w jsonb; t jsonb;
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
  select jsonb_agg(id order by id), jsonb_object_agg(id, unit) filter (where unit is not null) into w, t from app.share_wait where user_id = u.id;
  if w is not null then o := o || jsonb_build_object('waiting', w); end if;
  if t is not null then o := o || jsonb_build_object('units', t); end if;
  return o::json;
end $$;
notify pgrst, 'reload schema';
commit;
