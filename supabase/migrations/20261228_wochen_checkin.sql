-- Wochen-Check-in: Push bei Antwort des Coaches und Erinnerung am Sonntag um 17 Uhr (Berlin).
-- Daten liegen weiter in docs checkin/<Montag>. Gefahrlos wiederholbar.

-- 1) Coach antwortet auf den Check-in → Athlet
create or replace function public.trg_notify_checkin_reply()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.collection <> 'checkin' or new.deleted or new.data is null then return new; end if;
  if coalesce(new.data->>'reply','') = '' or new.data->>'replyTs' is not distinct from old.data->>'replyTs' then return new; end if;
  if auth.uid() = new.user_id then return new; end if;
  if not exists (select 1 from public.coach_clients c where c.client_id = new.user_id and c.coach_id = auth.uid()) then return new; end if;
  perform public.notify_user(new.user_id, 'Antwort auf deinen Check-in', left(new.data->>'reply', 120), './');
  return new;
exception when others then return new;
end;
$$;
revoke all on function public.trg_notify_checkin_reply() from public, anon, authenticated;
create or replace trigger notify_checkin_reply after update on public.docs for each row execute function public.trg_notify_checkin_reply();

-- 2) Erinnerung: läuft sonntags 15 und 16 Uhr UTC, sendet nur, wenn es in Berlin 17 Uhr ist (Sommer-/Winterzeit)
create or replace function public.checkin_reminder()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare r record; n int := 0; t timestamp := now() at time zone 'Europe/Berlin';
begin
  if extract(isodow from t) <> 7 or extract(hour from t) <> 17 then return 0; end if;
  for r in select distinct c.client_id from public.coach_clients c
    where c.client_id is not null and not exists (select 1 from public.docs d
      where d.user_id = c.client_id and d.path = 'checkin/' || to_char(date_trunc('week', t), 'YYYY-MM-DD') and not d.deleted and d.data->>'ts' is not null)
  loop
    perform public.notify_user(r.client_id, 'Zeit für deinen Wochen-Check-in', 'Wie lief deine Woche, und wann kannst du nächste Woche trainieren? Zwei Minuten.', './');
    n := n + 1;
  end loop;
  return n;
end;
$$;
revoke all on function public.checkin_reminder() from public, anon, authenticated;
select cron.schedule('checkin-reminder', '0 15,16 * * 0', 'select public.checkin_reminder()');
