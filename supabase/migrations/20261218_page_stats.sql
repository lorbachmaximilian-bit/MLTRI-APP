-- Anonyme Besucherzahlen: Aufrufe der Coaching-, Install- und Login-Seite, begonnene/abgeschickte
-- Anmeldungen und App-Installationen. Keine Cookies, keine IP, keine Geräte-ID, kein Name:
-- gespeichert werden nur Zeitpunkt, Ereignis, Seite und Quelle (z. B. "wa", "instagram.com").
create table if not exists public.page_events (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  event text not null check (event in ('view','form','signup','install')),
  page text not null check (page in ('coaching','install','login','app')),
  src text not null default 'direkt'
);
create index if not exists page_events_at_idx on public.page_events (at);
alter table public.page_events enable row level security;
-- keine Policies: niemand liest oder schreibt die Tabelle direkt, nur über die Funktionen unten.

create or replace function public.track(ev text, pg text, sr text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare s text := lower(left(regexp_replace(coalesce(sr,''), '[^A-Za-z0-9._-]', '', 'g'), 40));
begin
  if ev not in ('view','form','signup','install') or pg not in ('coaching','install','login','app') then return; end if;
  -- grobe Bremse gegen Spam: höchstens 3000 Ereignisse pro Stunde
  if (select count(*) from public.page_events where at > now() - interval '1 hour') >= 3000 then return; end if;
  insert into public.page_events (event, page, src) values (ev, pg, case when s = '' then 'direkt' else s end);
end $$;
revoke all on function public.track(text, text, text) from public;
grant execute on function public.track(text, text, text) to anon, authenticated;

-- Auswertung nur für Coaches
create or replace function public.page_stats()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare r jsonb;
begin
  if not public.is_coach_user(auth.uid()) then raise exception 'nur für Coaches'; end if;
  with e as (
    select event, page, src, (at at time zone 'Europe/Berlin')::date d from public.page_events
  ), today as (select (now() at time zone 'Europe/Berlin')::date t)
  select jsonb_build_object(
    'totals', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select event, page,
          count(*) filter (where d = (select t from today)) as heute,
          count(*) filter (where d > (select t from today) - 7) as tage7,
          count(*) filter (where d > (select t from today) - 30) as tage30,
          count(*) as gesamt
        from e group by event, page) x),
    'days', (select coalesce(jsonb_agg(x order by x.d desc), '[]'::jsonb) from (
        select d, count(*) filter (where event='view' and page='coaching') as coaching,
          count(*) filter (where event='form') as form,
          count(*) filter (where event='signup') as signup,
          count(*) filter (where event='install') as install,
          count(*) filter (where event='view' and page='install') as installpage
        from e where d > (select t from today) - 14 group by d) x),
    'sources', (select coalesce(jsonb_agg(x order by x.n desc), '[]'::jsonb) from (
        select src, count(*) as n from e where event='view' and page='coaching' and d > (select t from today) - 30
        group by src order by count(*) desc limit 10) x)
  ) into r;
  return r;
end $$;
revoke all on function public.page_stats() from public, anon;
grant execute on function public.page_stats() to authenticated;
