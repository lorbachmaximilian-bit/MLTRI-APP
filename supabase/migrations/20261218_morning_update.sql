-- Morgen-Update: Push an den Athleten, sobald der Coach (geplante Aufgabe, schreibt per SQL ohne auth.uid())
-- ein neues oder überarbeitetes morning/<datum>-Dokument speichert.
create or replace function public.trg_notify_morning()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.collection <> 'morning' or new.deleted or new.data is null then return new; end if;
  if auth.uid() is not null then return new; end if; -- nur Schreibvorgänge des Coach-Jobs
  if tg_op = 'UPDATE' and old.data->>'ts' is not distinct from new.data->>'ts' then return new; end if;
  perform public.notify_user(new.user_id,
    case when coalesce((new.data->>'rev')::int, 1) > 1 then 'Morgen-Update aktualisiert' else 'Dein Morgen-Update' end,
    left(coalesce(new.data->>'headline', 'Tagesform und Vorschläge für heute'), 120), './');
  return new;
exception when others then return new;
end;
$$;
revoke all on function public.trg_notify_morning() from public, anon, authenticated;
create or replace trigger notify_morning after insert or update on public.docs for each row execute function public.trg_notify_morning();
