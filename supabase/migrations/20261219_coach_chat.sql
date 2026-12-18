-- Chat zwischen Coach und Athlet (+ Fragen an den KI-Coach)
-- Keine neue Tabelle: jede Nachricht ist ein eigenes Dokument im Konto des Athleten,
--   docs chat/<id> = {id, thread:"coach"|"ki", from:"me"|"coach"|"ki", text, ts}
-- Gelesen-Stand: chatread/me = {coach:<ts>, ki:<ts>} (Athlet), chatread/coach = {ts} (Coach).
-- Schreibrechte kommen aus den bestehenden docs-Policies (eigenes Konto, Coach bei seinen Kunden).
-- KI-Antworten schreibt die geplante Coach-Aufgabe per SQL (siehe supabase/coach-chat/prompt.md).

------------------------------------------------------------------------------------------------
-- Coach: Posteingang (letzte Nachricht + ungelesene je Athlet)
------------------------------------------------------------------------------------------------
create or replace function public.coach_chat_inbox()
returns table (id uuid, name text, last_text text, last_from text, last_thread text, last_ts text, unread int)
language sql
stable
security definer
set search_path = ''
as $$
  with cl as (select c.client_id, c.name from public.coach_clients c where c.coach_id = (select auth.uid()))
  select cl.client_id,
    coalesce(cl.name, u.raw_user_meta_data->>'name', split_part(u.email, '@', 1)),
    l.data->>'text', l.data->>'from', l.data->>'thread', l.data->>'ts',
    (select count(*)::int from public.docs m
      where m.user_id = cl.client_id and m.collection = 'chat' and not m.deleted
        and m.data->>'thread' = 'coach' and m.data->>'from' = 'me'
        and m.data->>'ts' > coalesce((select r.data->>'ts' from public.docs r where r.user_id = cl.client_id and r.path = 'chatread/coach' and not r.deleted), ''))
  from cl
  join auth.users u on u.id = cl.client_id
  left join lateral (select m.data from public.docs m where m.user_id = cl.client_id and m.collection = 'chat' and not m.deleted
    order by m.data->>'ts' desc limit 1) l on true
  order by l.data->>'ts' desc nulls last, 2;
$$;
revoke all on function public.coach_chat_inbox() from public, anon;
grant execute on function public.coach_chat_inbox() to authenticated;

------------------------------------------------------------------------------------------------
-- Push bei neuen Nachrichten (eigener Trigger, unabhängig von trg_notify_docs)
------------------------------------------------------------------------------------------------
create or replace function public.trg_notify_chat()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare co uuid; who text; f text; th text; txt text;
begin
  if tg_op <> 'INSERT' or new.collection <> 'chat' or new.deleted or new.data is null then return new; end if;
  f := new.data->>'from'; th := new.data->>'thread'; txt := left(coalesce(new.data->>'text', ''), 120);
  select c.coach_id, c.name into co, who from public.coach_clients c where c.client_id = new.user_id order by c.created_at limit 1;
  if f = 'me' and th = 'coach' and co is not null and auth.uid() = new.user_id then
    perform public.notify_user(co, 'Nachricht von ' || coalesce(who, 'Athlet'), txt, './');
  elsif f = 'coach' and co is not null and auth.uid() = co then
    perform public.notify_user(new.user_id, 'Nachricht von deinem Coach', txt, './');
  elsif f = 'ki' and auth.uid() is null then -- schreibt nur die geplante Aufgabe (ohne Login)
    perform public.notify_user(new.user_id, 'Antwort vom KI-Coach', txt, './');
  end if;
  return new;
exception when others then return new;
end;
$$;
revoke all on function public.trg_notify_chat() from public, anon, authenticated;
create or replace trigger notify_chat after insert on public.docs for each row execute function public.trg_notify_chat();

-- Abfragen der geplanten KI-Aufgabe schneller machen
create index if not exists docs_chat_idx on public.docs (user_id, (data->>'ts')) where collection = 'chat';
