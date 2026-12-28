-- Push an den Athleten, wenn der Coach in der Athleten-Ansicht Feedback an einer Einheit schreibt.
-- Ersetzt nur die Funktion, der Trigger notify_docs bleibt unverändert. Gefahrlos wiederholbar.
create or replace function public.trg_notify_docs()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare co uuid; who text;
begin
  if new.deleted or new.data is null then return new; end if;
  if new.collection not in ('checkin','sessfb') then return new; end if;
  select c.coach_id, c.name into co, who from public.coach_clients c where c.client_id = new.user_id order by c.created_at limit 1;
  if co is null then return new; end if;
  -- Coach schreibt Feedback an der Einheit → Athlet
  if new.collection = 'sessfb' and auth.uid() = co and co <> new.user_id and new.data->'msgs'->-1->>'from' = 'coach'
     and (tg_op = 'INSERT' or jsonb_array_length(coalesce(old.data->'msgs','[]'::jsonb)) < jsonb_array_length(coalesce(new.data->'msgs','[]'::jsonb))) then
    perform public.notify_user(new.user_id, 'Feedback von deinem Coach', left(coalesce(new.data->'msgs'->-1->>'text',''), 120), './');
    return new;
  end if;
  if auth.uid() is distinct from new.user_id then return new; end if; -- nur wenn der Athlet selbst schreibt
  if new.collection = 'checkin' and (tg_op = 'INSERT' or old.data->>'ts' is distinct from new.data->>'ts') then
    perform public.notify_user(co, 'Wochen-Check-in', coalesce(who,'') || ' hat den Check-in ausgefüllt.', './');
  elsif new.collection = 'sessfb' and new.data->'msgs'->-1->>'from' = 'me'
        and (tg_op = 'INSERT' or jsonb_array_length(coalesce(old.data->'msgs','[]'::jsonb)) < jsonb_array_length(coalesce(new.data->'msgs','[]'::jsonb))) then
    perform public.notify_user(co, 'Antwort von ' || coalesce(who,'Athlet'), left(coalesce(new.data->'msgs'->-1->>'text',''), 120), './');
  end if;
  return new;
exception when others then return new;
end;
$$;
revoke all on function public.trg_notify_docs() from public, anon, authenticated;
