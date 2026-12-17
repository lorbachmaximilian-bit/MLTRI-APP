-- Tri-App: Supabase-Schema. Eingespielt am 17.12.2026 in Projekt mltri-app (ugfeawsptsrtthjevkha, Frankfurt).
-- Ein Dokument = eine Zeile. Pfad wie in der App: "plan/2026-12-17", "log/<id>", "settings/profile" …
-- So bleibt die bestehende db.doc()/db.collection()-Schnittstelle der App unverändert.

create table if not exists public.docs (
  user_id    uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  path       text        not null check (path ~ '^[a-z_]+/[^/]+$'),
  collection text        generated always as (split_part(path, '/', 1)) stored,
  data       jsonb,                                   -- null, wenn gelöscht
  deleted    boolean     not null default false,      -- weiches Löschen, damit andere Geräte es mitbekommen
  updated_at timestamptz not null default now(),
  primary key (user_id, path)
);
create index if not exists docs_user_updated on public.docs (user_id, updated_at);
create index if not exists docs_user_collection on public.docs (user_id, collection);

-- updated_at immer vom Server setzen (Grundlage für den Abgleich)
create or replace function public.touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$ begin new.updated_at := now(); return new; end $$;
drop trigger if exists docs_touch on public.docs;
create trigger docs_touch before insert or update on public.docs
  for each row execute function public.touch_updated_at();

alter table public.docs enable row level security;
create policy "docs: eigene lesen"     on public.docs for select to authenticated using (user_id = (select auth.uid()));
create policy "docs: eigene anlegen"   on public.docs for insert to authenticated with check (user_id = (select auth.uid()));
create policy "docs: eigene ändern"    on public.docs for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "docs: eigene löschen"   on public.docs for delete to authenticated using (user_id = (select auth.uid()));

-- App-Versionen: der Lader holt die neueste aktive Version.
-- Schreiben nur per SQL/Service-Role (Claude über den Connector), nie aus dem Browser.
create table if not exists public.app_versions (
  version    integer generated always as identity primary key,
  html       text        not null,
  notes      text,
  active     boolean     not null default false,
  created_at timestamptz not null default now()
);
alter table public.app_versions enable row level security;
create policy "app: aktive Versionen lesen" on public.app_versions
  for select to authenticated using (active);

-- Optional: Live-Abgleich zwischen Geräten (Handy <-> Laptop)
alter publication supabase_realtime add table public.docs;
