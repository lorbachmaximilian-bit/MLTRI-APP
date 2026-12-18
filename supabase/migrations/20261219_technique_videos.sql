-- Technik-Videos: Athlet lädt ein kurzes Schwimm-/Lauf-/Rad-Video hoch, der Coach gibt Feedback
-- mit Notizen an Zeitpunkten im Video. Supabase Free: 1 GB Speicher, 50 MB pro Datei, 5 GB Egress/Monat.
-- Darum: App komprimiert auf 720p und max. 60 s (~10–15 MB), Bucket-Limit 50 MB, max. 6 Videos mit Datei
-- je Athlet, Gesamt-Deckel 850 MB. Notizen und Feedback bleiben, die Videodatei wird 60 Tage nach dem
-- Feedback gelöscht (beim Öffnen des Coach-Bereichs, siehe App).

-- 1) Privater Speicher-Bucket. Pfad: <athlet-uid>/<video-id>.<endung>
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('technique-videos', 'technique-videos', false, 52428800, array['video/mp4','video/webm','video/quicktime'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- 2) Tabelle (nur über die Funktionen unten erreichbar)
create table if not exists public.technique_videos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  sport text not null default 'swim' check (sport in ('swim','run','bike','other')),
  title text,
  question text,
  path text not null unique,
  mime text,
  size_bytes bigint not null default 0 check (size_bytes between 0 and 52428800),
  duration_s numeric,
  status text not null default 'upload' check (status in ('upload','neu','feedback')),
  notes jsonb not null default '[]'::jsonb,       -- [{t: Sekunde, text, by: 'coach'|'athlete', at}]
  feedback text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  file_deleted_at timestamptz
);
alter table public.technique_videos enable row level security;
revoke all on public.technique_videos from anon, authenticated;
create index if not exists technique_videos_user on public.technique_videos (user_id, created_at desc);

-- Darf der angemeldete Nutzer dieses Video sehen? (eigenes oder von einem eigenen Athleten)
create or replace function public.video_can_see(owner uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select owner = (select auth.uid()) or public.is_coach_of(owner);
$$;
-- Darf er Coach-Feedback geben? (Coach des Athleten, oder ein Coach bei seinem eigenen Video)
create or replace function public.video_can_review(owner uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_coach_of(owner) or (owner = (select auth.uid()) and public.is_coach_user(owner));
$$;
revoke all on function public.video_can_see(uuid) from public, anon;
revoke all on function public.video_can_review(uuid) from public, anon;
grant execute on function public.video_can_see(uuid) to authenticated;
grant execute on function public.video_can_review(uuid) to authenticated;

-- 3) Regeln für die Dateien (Hilfsfunktionen mit Textvergleich, damit fremde Dateinamen nie einen Fehler werfen)
create or replace function public.video_folder_ok(objname text)
returns boolean language sql stable security definer set search_path = '' as $$
  select split_part(objname, '/', 1) = (select auth.uid())::text
      or exists (select 1 from public.coach_clients c where c.coach_id = (select auth.uid()) and c.client_id::text = split_part(objname, '/', 1));
$$;
create or replace function public.video_upload_ok(objname text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.technique_videos v where v.path = objname and v.user_id = (select auth.uid()) and v.status = 'upload');
$$;
revoke all on function public.video_folder_ok(text) from public, anon;
revoke all on function public.video_upload_ok(text) from public, anon;
grant execute on function public.video_folder_ok(text) to authenticated;
grant execute on function public.video_upload_ok(text) to authenticated;
drop policy if exists "technique: hochladen" on storage.objects;
create policy "technique: hochladen" on storage.objects for insert to authenticated
  with check (bucket_id = 'technique-videos' and public.video_upload_ok(name));
drop policy if exists "technique: ansehen" on storage.objects;
create policy "technique: ansehen" on storage.objects for select to authenticated
  using (bucket_id = 'technique-videos' and public.video_folder_ok(name));
drop policy if exists "technique: löschen" on storage.objects;
create policy "technique: löschen" on storage.objects for delete to authenticated
  using (bucket_id = 'technique-videos' and public.video_folder_ok(name));

-- 4) Funktionen für die App
-- Platz reservieren (vor dem Hochladen). Liefert {id, path}.
create or replace function public.video_create(sport text, title text, question text, ext text, mime text, size_bytes bigint, duration_s numeric)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := (select auth.uid()); vid uuid := gen_random_uuid(); p text; used bigint; mine int;
begin
  if me is null then raise exception 'nicht angemeldet'; end if;
  if size_bytes is null or size_bytes <= 0 or size_bytes > 52428800 then raise exception 'Video zu groß (max. 50 MB)'; end if;
  if coalesce(duration_s, 0) > 95 then raise exception 'Video zu lang (max. 60 Sekunden)'; end if;
  if ext not in ('mp4','webm','mov') then raise exception 'Format nicht unterstützt'; end if;
  -- abgebrochene Uploads aufräumen
  delete from public.technique_videos t where t.user_id = me and t.status = 'upload' and t.created_at < now() - interval '2 hours';
  select count(*) into mine from public.technique_videos t where t.user_id = me and t.file_deleted_at is null;
  if mine >= 6 then raise exception 'Maximal 6 Videos gleichzeitig. Bitte ein altes Video löschen.'; end if;
  select coalesce(sum(t.size_bytes), 0) into used from public.technique_videos t where t.file_deleted_at is null;
  if used + size_bytes > 891289600 then raise exception 'Video-Speicher ist voll. Bitte deinem Coach Bescheid geben.'; end if;
  p := me::text || '/' || vid::text || '.' || ext;
  insert into public.technique_videos (id, user_id, sport, title, question, path, mime, size_bytes, duration_s)
  values (vid, me, case when sport in ('swim','run','bike','other') then sport else 'other' end,
          left(nullif(trim(title), ''), 80), left(nullif(trim(question), ''), 1000), p, left(mime, 60), size_bytes, duration_s);
  return jsonb_build_object('id', vid, 'path', p);
end;
$$;

-- Upload fertig → Coach bekommt eine Nachricht
create or replace function public.video_ready(video uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v public.technique_videos; real_size bigint;
begin
  select * into v from public.technique_videos t where t.id = video and t.user_id = (select auth.uid()) and t.status = 'upload';
  if not found then return false; end if;
  select (o.metadata->>'size')::bigint into real_size from storage.objects o where o.bucket_id = 'technique-videos' and o.name = v.path;
  if real_size is null then return false; end if;
  update public.technique_videos t set status = 'neu', size_bytes = real_size where t.id = video;
  return true;
end;
$$;

-- Liste: eigene Videos + (für Coaches) die Videos der eigenen Athleten
create or replace function public.video_list()
returns table (id uuid, user_id uuid, name text, mine boolean, sport text, title text, question text, path text, mime text,
  size_bytes bigint, duration_s numeric, status text, notes jsonb, feedback text, created_at timestamptz, reviewed_at timestamptz,
  file_deleted_at timestamptz, can_review boolean)
language sql stable security definer set search_path = '' as $$
  select t.id, t.user_id,
    coalesce(cc.name, u.raw_user_meta_data->>'name', split_part(u.email, '@', 1)),
    t.user_id = (select auth.uid()), t.sport, t.title, t.question, t.path, t.mime, t.size_bytes, t.duration_s, t.status,
    t.notes, t.feedback, t.created_at, t.reviewed_at, t.file_deleted_at, public.video_can_review(t.user_id)
  from public.technique_videos t
  join auth.users u on u.id = t.user_id
  left join public.coach_clients cc on cc.client_id = t.user_id and cc.coach_id = (select auth.uid())
  where t.status <> 'upload' and public.video_can_see(t.user_id)
  order by t.created_at desc
  limit 200;
$$;

-- Notiz an einer Stelle im Video (Coach oder Athlet). Liefert die neuen Notizen.
create or replace function public.video_note_add(video uuid, t numeric, body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v public.technique_videos; who text; n jsonb;
begin
  select * into v from public.technique_videos x where x.id = video;
  if not found or not public.video_can_see(v.user_id) then raise exception 'kein Zugriff'; end if;
  if nullif(trim(body), '') is null then raise exception 'leer'; end if;
  if jsonb_array_length(v.notes) >= 100 then raise exception 'zu viele Notizen'; end if;
  who := case when public.video_can_review(v.user_id) then 'coach' else 'athlete' end;
  n := v.notes || jsonb_build_array(jsonb_build_object('t', round(greatest(coalesce(t, 0), 0), 2), 'text', left(trim(body), 1000), 'by', who, 'at', now()));
  update public.technique_videos x set notes = n where x.id = video;
  return n;
end;
$$;

-- Notiz löschen (nur eigene Notizen; Coach darf alle)
create or replace function public.video_note_del(video uuid, idx int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v public.technique_videos; who text; n jsonb;
begin
  select * into v from public.technique_videos x where x.id = video;
  if not found or not public.video_can_see(v.user_id) then raise exception 'kein Zugriff'; end if;
  if idx < 0 or idx >= jsonb_array_length(v.notes) then return v.notes; end if;
  who := case when public.video_can_review(v.user_id) then 'coach' else 'athlete' end;
  if who <> 'coach' and v.notes->idx->>'by' <> 'athlete' then raise exception 'nur eigene Notizen'; end if;
  n := v.notes - idx;
  update public.technique_videos x set notes = n where x.id = video;
  return n;
end;
$$;

-- Coach-Feedback speichern. done=true → "Feedback fertig", Athlet bekommt eine Nachricht.
create or replace function public.video_feedback(video uuid, body text, done boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v public.technique_videos;
begin
  select * into v from public.technique_videos x where x.id = video;
  if not found or not public.video_can_review(v.user_id) then raise exception 'kein Zugriff'; end if;
  update public.technique_videos x set feedback = left(nullif(trim(body), ''), 5000),
    status = case when done then 'feedback' else case when x.status = 'upload' then 'upload' else 'neu' end end,
    reviewed_at = case when done then now() else null end
  where x.id = video;
  return true;
end;
$$;

-- Videodatei ist gelöscht (die App löscht die Datei vorher im Speicher). Notizen + Feedback bleiben.
-- Mit drop=true verschwindet der ganze Eintrag (nur der Athlet selbst).
create or replace function public.video_file_gone(video uuid, drop_row boolean default false)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v public.technique_videos;
begin
  select * into v from public.technique_videos x where x.id = video;
  if not found or not public.video_can_see(v.user_id) then return false; end if;
  if exists (select 1 from storage.objects o where o.bucket_id = 'technique-videos' and o.name = v.path) then
    raise exception 'Datei ist noch da';
  end if;
  if drop_row and v.user_id = (select auth.uid()) then delete from public.technique_videos x where x.id = video;
  else update public.technique_videos x set file_deleted_at = coalesce(x.file_deleted_at, now()) where x.id = video; end if;
  return true;
end;
$$;

-- Speicherstand für den Coach-Bereich
create or replace function public.video_storage()
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when public.is_coach_user((select auth.uid())) then
    jsonb_build_object('used', coalesce(sum(size_bytes) filter (where file_deleted_at is null), 0),
                       'files', count(*) filter (where file_deleted_at is null), 'limit', 891289600)
  else null end
  from public.technique_videos;
$$;

revoke all on function public.video_create(text, text, text, text, text, bigint, numeric) from public, anon;
revoke all on function public.video_ready(uuid) from public, anon;
revoke all on function public.video_list() from public, anon;
revoke all on function public.video_note_add(uuid, numeric, text) from public, anon;
revoke all on function public.video_note_del(uuid, int) from public, anon;
revoke all on function public.video_feedback(uuid, text, boolean) from public, anon;
revoke all on function public.video_file_gone(uuid, boolean) from public, anon;
revoke all on function public.video_storage() from public, anon;
grant execute on function public.video_create(text, text, text, text, text, bigint, numeric) to authenticated;
grant execute on function public.video_ready(uuid) to authenticated;
grant execute on function public.video_list() to authenticated;
grant execute on function public.video_note_add(uuid, numeric, text) to authenticated;
grant execute on function public.video_note_del(uuid, int) to authenticated;
grant execute on function public.video_feedback(uuid, text, boolean) to authenticated;
grant execute on function public.video_file_gone(uuid, boolean) to authenticated;
grant execute on function public.video_storage() to authenticated;

-- 5) Benachrichtigungen: neues Video → Coach, Feedback fertig / neue Coach-Notiz → Athlet, Athleten-Notiz → Coach
create or replace function public.trg_notify_video()
returns trigger language plpgsql security definer set search_path = '' as $$
declare co uuid; who text; sp text;
begin
  select c.coach_id, c.name into co, who from public.coach_clients c where c.client_id = new.user_id order by c.created_at limit 1;
  sp := case new.sport when 'swim' then 'Schwimmen' when 'run' then 'Laufen' when 'bike' then 'Rad' else 'Technik' end;
  if new.status = 'neu' and old.status = 'upload' then
    perform public.notify_user(co, 'Neues Technik-Video', coalesce(who, 'Athlet') || ' · ' || sp || coalesce(' · ' || new.title, ''), './');
  elsif new.status = 'feedback' and old.status is distinct from 'feedback' then
    perform public.notify_user(new.user_id, 'Feedback zu deinem Video', sp || coalesce(' · ' || new.title, '') || ': dein Coach hat es sich angesehen.', './');
  elsif jsonb_array_length(new.notes) > jsonb_array_length(old.notes) and new.notes->-1->>'by' = 'athlete' and co is not null then
    perform public.notify_user(co, 'Frage zum Video von ' || coalesce(who, 'Athlet'), left(new.notes->-1->>'text', 120), './');
  end if;
  return new;
exception when others then return new;
end;
$$;
revoke all on function public.trg_notify_video() from public, anon, authenticated;
drop trigger if exists notify_video on public.technique_videos;
create trigger notify_video after update on public.technique_videos for each row execute function public.trg_notify_video();
