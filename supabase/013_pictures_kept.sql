-- A picture that is taken out in the app is kept for 90 days in app.photos_bin (as long as all of
-- them together are not more than 120 MB), so that a mistake can be put right. Only the server can
-- read it. To put one back: write its data into app.photos again, with gone = false,
-- rev = nextval('app.rev_seq'), updated_at = now().
-- A picture with more people stays as long as one of them has his piece of it ("part-<its id>-..."):
-- an older copy of the app takes it out too early, and gets it back.
-- r_photo_lost: the ones that are missing all the same. A phone that still has one sends it again.
-- On the live server since 2026-12-24. Run after 012; safe to run again.
begin;
create table if not exists app.photos_bin(
  id text not null, entry_key text not null, type text not null, data text, created bigint not null,
  gone boolean not null, rev bigint not null, updated_at timestamptz not null, updated_by uuid,
  binned_at timestamptz not null default now(), why text
);
alter table app.photos_bin enable row level security;
revoke all on app.photos_bin from public, anon, authenticated;

create or replace function public.r_photo_del(p_token text, p_device text, p_id text) returns void
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users; p app.photos;
begin
  u := app.who(p_token, p_device);
  if not app.may_edit(u) then return; end if;
  select * into p from app.photos where id = p_id and app.key_ok(app.may_see(u), entry_key) for update;
  if not found then return; end if;
  if not p.gone and exists (select 1 from app.photos x where not x.gone and starts_with(x.id, 'part-' || p_id || '-')) then
    update app.photos set rev = nextval('app.rev_seq'), updated_at = now() where id = p_id;
    return;
  end if;
  if p.data is not null then
    insert into app.photos_bin(id, entry_key, type, data, created, gone, rev, updated_at, updated_by, why)
      values (p.id, p.entry_key, p.type, p.data, p.created, p.gone, p.rev, p.updated_at, p.updated_by, 'taken out in the app');
    delete from app.photos_bin b using (
      select ctid as at, binned_at, sum(octet_length(data)) over (order by binned_at desc, id) as together from app.photos_bin
    ) l where b.ctid = l.at and (l.together > 120000000 or l.binned_at < now() - interval '90 days');
  end if;
  update app.photos set gone = true, data = null, rev = nextval('app.rev_seq'),
    updated_at = now(), updated_by = u.id where id = p_id;
end $$;

create or replace function public.r_photo_lost(p_token text, p_device text) returns json
language plpgsql security definer set search_path = app, extensions, public as $$
declare u app.users;
begin
  u := app.who(p_token, p_device);
  if not app.may_edit(u) or app.may_see(u) is not null then return '[]'::json; end if;
  return coalesce((select json_agg(s.id order by s.id) from (
    select distinct (regexp_match(x.id, '^part-(.+)-[0-9]+x[0-9]+-[^-]+$'))[1] as id
      from app.photos x where not x.gone and starts_with(x.id, 'part-')) s
    where s.id is not null and not exists (
      select 1 from app.photos w where w.id = s.id and not w.gone and w.data is not null)), '[]'::json);
end $$;
revoke all on function public.r_photo_del(text, text, text), public.r_photo_lost(text, text) from public;
grant execute on function public.r_photo_del(text, text, text), public.r_photo_lost(text, text) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
