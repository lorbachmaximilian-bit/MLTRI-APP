-- Mehrere Nutzer: eigener intervals.icu-Schlüssel pro Nutzer, Coach-Liste.
-- Schlüssel sind aus dem Browser NUR schreibbar (über set_intervals_key), nie lesbar.
-- Nur die Edge Function (service_role) liest sie.

create table if not exists public.integrations (
  user_id uuid primary key references auth.users(id) on delete cascade,
  intervals_key text,
  updated_at timestamptz not null default now()
);
alter table public.integrations enable row level security;
revoke all on public.integrations from anon, authenticated;

-- Wer Coach ist (darf später Kunden sehen; sein Schlüssel kann noch aus dem Secret INTERVALS_API_KEY kommen).
create table if not exists public.coaches (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.coaches enable row level security;
revoke all on public.coaches from anon, authenticated;

-- Schlüssel speichern (leer = entfernen). Gibt true zurück, wenn ein Schlüssel hinterlegt ist.
create or replace function public.set_intervals_key(key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  k text := nullif(btrim(coalesce(key, '')), '');
begin
  if auth.uid() is null then
    raise exception 'nicht angemeldet';
  end if;
  if k is not null and k !~ '^[A-Za-z0-9]{10,100}$' then
    raise exception 'Schlüssel sieht nicht richtig aus';
  end if;
  insert into public.integrations (user_id, intervals_key, updated_at)
  values (auth.uid(), k, now())
  on conflict (user_id) do update set intervals_key = excluded.intervals_key, updated_at = now();
  -- alten Abgleich-Stand verwerfen, damit beim nächsten Lauf alles neu gesendet wird
  update public.docs set data = null, deleted = true
  where user_id = auth.uid() and path = 'sync/intervals';
  return k is not null;
end;
$$;

-- Status für die App: verbunden?, letzter Abgleich, letzter Fehler. Gibt den Schlüssel nie zurück.
create or replace function public.intervals_status()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'connected', exists (select 1 from public.integrations i where i.user_id = auth.uid() and i.intervals_key is not null),
    'coachKey', exists (select 1 from public.coaches c where c.user_id = auth.uid()),
    'last', (select d.data->>'last' from public.docs d where d.user_id = auth.uid() and d.path = 'sync/intervals'),
    'error', (select d.data->>'error' from public.docs d where d.user_id = auth.uid() and d.path = 'sync/intervals')
  );
$$;

revoke all on function public.set_intervals_key(text) from public, anon;
revoke all on function public.intervals_status() from public, anon;
grant execute on function public.set_intervals_key(text) to authenticated;
grant execute on function public.intervals_status() to authenticated;
