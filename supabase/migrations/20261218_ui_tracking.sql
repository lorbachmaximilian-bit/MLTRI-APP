-- Klick- und Funnel-Statistik (anonym) + Nachweis, wer wann AGB / Datenschutz akzeptiert hat.
--
-- 1) ui_events: welche Buttons werden gesehen/geklickt, welche Schritte erreicht, wo springen Leute ab.
--    Gespeichert werden NUR: Zeitpunkt, Seite, Art, Element-Name (z. B. "nav:plan", "btn:Speichern"),
--    eine zufällige Besuchs-Kennung (nur für diesen einen Seitenaufruf im Arbeitsspeicher, nichts auf dem Gerät),
--    Quelle (z. B. "wa") und Rolle (gast/athlet). Keine Nutzer-ID, keine IP, kein Name, keine Cookies.
--    Coaches werden nicht gezählt.
create table if not exists public.ui_events (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  page text not null check (page in ('coaching','login','app','install')),
  kind text not null check (kind in ('click','seen','step','screen')),
  el text not null,
  sid text not null,
  src text not null default 'direkt',
  role text not null default 'gast' check (role in ('gast','athlet'))
);
create index if not exists ui_events_at_idx on public.ui_events (at);
alter table public.ui_events enable row level security;
-- keine Policies: nur über die Funktionen unten

create or replace function public.track_ui(pg text, sid text, sr text, evs jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s text := lower(left(regexp_replace(coalesce(sr,''), '[^A-Za-z0-9._-]', '', 'g'), 40));
  i text := left(regexp_replace(coalesce(sid,''), '[^A-Za-z0-9]', '', 'g'), 16);
  r text := 'gast';
  e jsonb;
  n int := 0;
begin
  if pg not in ('coaching','login','app','install') or length(i) < 6 or jsonb_typeof(evs) <> 'array' then return; end if;
  if auth.uid() is not null then
    if public.is_coach_user(auth.uid()) then return; end if; -- Coaches nicht mitzählen
    r := 'athlet';
  end if;
  -- grobe Bremse gegen Spam: höchstens 20000 Ereignisse pro Stunde
  if (select count(*) from public.ui_events where at > now() - interval '1 hour') >= 20000 then return; end if;
  -- Aufbewahrung: Statistik-Einträge nach 14 Monaten löschen (siehe datenschutz.html)
  if random() < 0.01 then delete from public.ui_events where at < now() - interval '14 months'; end if;
  for e in select * from jsonb_array_elements(evs) loop
    n := n + 1; exit when n > 60;
    if (e->>'k') in ('click','seen','step','screen') and coalesce(e->>'e','') <> '' then
      insert into public.ui_events (page, kind, el, sid, src, role)
      values (pg, e->>'k',
              left(regexp_replace(e->>'e', '[^A-Za-z0-9ÄÖÜäöüß:._/ +#–-]', '', 'g'), 60),
              i, case when s = '' then 'direkt' else s end, r);
    end if;
  end loop;
end $$;
revoke all on function public.track_ui(text, text, text, jsonb) from public;
grant execute on function public.track_ui(text, text, text, jsonb) to anon, authenticated;

-- Auswertung nur für Coaches
create or replace function public.ui_stats(days int default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare r jsonb; since timestamptz := now() - make_interval(days => greatest(1, least(coalesce(days,30), 365)));
begin
  if not public.is_coach_user(auth.uid()) then raise exception 'nur für Coaches'; end if;
  with e as (select * from public.ui_events where at >= since)
  select jsonb_build_object(
    'days', greatest(1, least(coalesce(days,30), 365)),
    'visits', (select coalesce(jsonb_object_agg(page, n), '{}'::jsonb) from (select page, count(distinct sid) n from e group by page) x),
    -- Buttons: wie oft gesehen (Besuche) und geklickt (Klicks und Besuche mit Klick)
    'els', (select coalesce(jsonb_agg(x order by x.page, x.clicks desc, x.seen desc), '[]'::jsonb) from (
        select page, el,
          count(distinct sid) filter (where kind='seen') as seen,
          count(*) filter (where kind='click') as clicks,
          count(distinct sid) filter (where kind='click') as visits
        from e where kind in ('seen','click') group by page, el) x),
    -- Schritte (Funnel) und Bildschirme: wie viele Besuche haben den Schritt erreicht
    'steps', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select page, kind, el, count(distinct sid) as visits from e where kind in ('step','screen') group by page, kind, el) x),
    -- Absprung: letzter erreichter Schritt je Besuch
    'exits', (select coalesce(jsonb_agg(x order by x.n desc), '[]'::jsonb) from (
        select page, el, count(*) n from (
          select distinct on (sid) sid, page, el from e where kind = 'step' order by sid, at desc, id desc) l
        group by page, el) x)
  ) into r;
  return r;
end $$;
revoke all on function public.ui_stats(int) from public, anon;
grant execute on function public.ui_stats(int) to authenticated;

-- 2) Zustimmungen: AGB, Datenschutz, Gesundheitsdaten (Art. 9 DSGVO), mit Version und Zeitpunkt.
--    Nur anhängen (kein Ändern/Löschen durch Nutzer), damit es als Nachweis taugt.
create table if not exists public.legal_acceptances (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  doc text not null check (doc in ('agb','datenschutz','gesundheit')),
  version text not null,
  via text not null default 'app',
  at timestamptz not null default now()
);
create index if not exists legal_acceptances_user_idx on public.legal_acceptances (user_id, doc, at desc);
alter table public.legal_acceptances enable row level security;
drop policy if exists legal_own_read on public.legal_acceptances;
create policy legal_own_read on public.legal_acceptances for select to authenticated using (user_id = auth.uid());

create or replace function public.legal_accept(docs text[], ver text, via text default 'app')
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare d text;
begin
  if auth.uid() is null then raise exception 'nicht angemeldet'; end if;
  if ver !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'Version ungültig'; end if;
  foreach d in array docs loop
    if d in ('agb','datenschutz','gesundheit') then
      insert into public.legal_acceptances (user_id, doc, version, via)
      values (auth.uid(), d, ver, left(regexp_replace(coalesce(via,'app'), '[^a-z_-]', '', 'g'), 20));
    end if;
  end loop;
end $$;
revoke all on function public.legal_accept(text[], text, text) from public, anon;
grant execute on function public.legal_accept(text[], text, text) to authenticated;

-- Stand für den angemeldeten Nutzer: zuletzt akzeptierte Version je Dokument + ob Coach
create or replace function public.legal_status()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'coach', public.is_coach_user(auth.uid()),
    'docs', coalesce((select jsonb_object_agg(doc, v) from (
        select distinct on (doc) doc, jsonb_build_object('version', version, 'at', at) v
        from public.legal_acceptances where user_id = auth.uid() order by doc, at desc) x), '{}'::jsonb));
$$;
revoke all on function public.legal_status() from public, anon;
grant execute on function public.legal_status() to authenticated;

-- Coach: Zustimmungen seiner Athleten (Nachweis)
create or replace function public.legal_coach()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare r jsonb;
begin
  if not public.is_coach_user(auth.uid()) then raise exception 'nur für Coaches'; end if;
  select coalesce(jsonb_agg(x order by x.at desc), '[]'::jsonb) into r from (
    select c.name, a.doc, a.version, a.via, a.at
    from public.legal_acceptances a join public.coach_clients c on c.client_id = a.user_id and c.coach_id = auth.uid()) x;
  return r;
end $$;
revoke all on function public.legal_coach() from public, anon;
grant execute on function public.legal_coach() to authenticated;
