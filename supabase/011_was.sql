-- What a line was before it was changed or taken off is kept for 90 days, so that a mistake can
-- be put right, whoever made it. Only the server can read it. To put one back: write its v and
-- gone into app.overlay again, with rev = nextval('app.rev_seq'), updated_at = now().
-- On the live server since 2026-12-24. Run after 010; safe to run again.
begin;
create table if not exists app.overlay_was(
  n bigint generated always as identity primary key,
  k text not null, v jsonb, gone boolean not null, rev bigint not null, at timestamptz, by_user uuid,
  until timestamptz not null default now(), next_user uuid -- when it was replaced, and by whom
);
create index if not exists overlay_was_k on app.overlay_was(k, n);
alter table app.overlay_was enable row level security;
revoke all on app.overlay_was from public, anon, authenticated;

create or replace function app.keep_was() returns trigger
language plpgsql security definer set search_path = app, public as $$
begin
  begin
    if tg_op = 'DELETE' then
      insert into app.overlay_was(k, v, gone, rev, at, by_user) values (old.k, old.v, old.gone, old.rev, old.updated_at, old.updated_by);
    elsif old.v is distinct from new.v or old.gone is distinct from new.gone then
      insert into app.overlay_was(k, v, gone, rev, at, by_user, next_user) values (old.k, old.v, old.gone, old.rev, old.updated_at, old.updated_by, new.updated_by);
    end if;
    if random() < 0.01 then delete from app.overlay_was where until < now() - interval '90 days'; end if;
  exception when others then null; -- it is never in the way of what somebody saves
  end;
  return null;
end $$;
revoke all on function app.keep_was() from public, anon, authenticated;
drop trigger if exists keep_was on app.overlay;
create trigger keep_was after update or delete on app.overlay for each row execute function app.keep_was();
commit;
