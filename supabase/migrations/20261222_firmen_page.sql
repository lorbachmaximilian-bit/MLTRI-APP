-- Firmenseite (firmen.html) in die anonyme Besucher- und Klick-Statistik aufnehmen.
alter table public.page_events drop constraint if exists page_events_page_check;
alter table public.page_events add constraint page_events_page_check check (page in ('coaching','install','login','app','firmen'));
alter table public.ui_events drop constraint if exists ui_events_page_check;
alter table public.ui_events add constraint ui_events_page_check check (page in ('coaching','login','app','install','firmen'));

create or replace function public.track(ev text, pg text, sr text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare s text := lower(left(regexp_replace(coalesce(sr,''), '[^A-Za-z0-9._-]', '', 'g'), 40));
begin
  if ev not in ('view','form','signup','install') or pg not in ('coaching','install','login','app','firmen') then return; end if;
  if (select count(*) from public.page_events where at > now() - interval '1 hour') >= 3000 then return; end if;
  insert into public.page_events (event, page, src) values (ev, pg, case when s = '' then 'direkt' else s end);
end $$;

create or replace function public.track_ui(pg text, sid text, sr text, evs jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  s text := lower(left(regexp_replace(coalesce(sr,''), '[^A-Za-z0-9._-]', '', 'g'), 40));
  i text := left(regexp_replace(coalesce(sid,''), '[^A-Za-z0-9]', '', 'g'), 16);
  r text := 'gast';
  e jsonb;
  n int := 0;
begin
  if pg not in ('coaching','login','app','install','firmen') or length(i) < 6 or jsonb_typeof(evs) <> 'array' then return; end if;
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
      values (pg, e->>'k', left(regexp_replace(e->>'e', '[^A-Za-z0-9ÄÖÜäöüß:._/ +#–-]', '', 'g'), 60),
              i, case when s = '' then 'direkt' else s end, r);
    end if;
  end loop;
end $$;
