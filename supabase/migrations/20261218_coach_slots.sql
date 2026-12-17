-- Termine: Coach stellt freie Termine ein (Call, Personal Training, Erstgespräch), Athleten buchen sie in der App.
-- Passt kein Termin, schickt der Athlet eine Wunschtermin-Anfrage, die der Coach bestätigt oder absagt.

create table if not exists public.coach_slots (
  id bigint generated always as identity primary key,
  coach_id uuid not null references auth.users(id) on delete cascade,
  starts_at timestamptz not null,
  minutes int not null default 30 check (minutes between 10 and 240),
  kind text not null default 'call' check (kind in ('erstgespraech','call','training')),
  place text,
  status text not null default 'frei' check (status in ('frei','gebucht','anfrage','abgesagt')),
  client_id uuid references auth.users(id) on delete set null,
  client_note text,
  booked_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.coach_slots enable row level security;
revoke all on public.coach_slots from anon, authenticated;
create index if not exists coach_slots_coach on public.coach_slots (coach_id, starts_at);
create index if not exists coach_slots_client on public.coach_slots (client_id, starts_at);

-- Mein Coach (für Athleten). Leer, wenn man keinen hat.
create or replace function public.my_coach()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', c.coach_id, 'name', coalesce(u.raw_user_meta_data->>'name', 'Maximilian'))
  from public.coach_clients c join auth.users u on u.id = c.coach_id
  where c.client_id = (select auth.uid()) order by c.created_at limit 1;
$$;

-- Coach: Termin anlegen
create or replace function public.slot_add(starts timestamptz, mins int, kind text, place text default null)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare new_id bigint;
begin
  if not exists (select 1 from public.coaches where user_id = auth.uid()) then raise exception 'nur für Coaches'; end if;
  insert into public.coach_slots (coach_id, starts_at, minutes, kind, place) values (auth.uid(), starts, mins, kind, nullif(btrim(coalesce(place,'')),''))
  returning id into new_id;
  return new_id;
end;
$$;

-- Coach: Status setzen (Anfrage bestätigen = gebucht, absagen = abgesagt, wieder freigeben = frei)
create or replace function public.slot_set(slot bigint, new_status text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new_status not in ('frei','gebucht','abgesagt') then raise exception 'Status unbekannt'; end if;
  update public.coach_slots set status = new_status,
    client_id = case when new_status = 'frei' then null else client_id end,
    client_note = case when new_status = 'frei' then null else client_note end
  where id = slot and coach_id = auth.uid();
  return found;
end;
$$;

-- Coach: kommende Termine + Anfragen mit Namen
create or replace function public.slots_coach()
returns table (id bigint, starts_at timestamptz, minutes int, kind text, place text, status text, client_id uuid, client_name text, client_note text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.starts_at, s.minutes, s.kind, s.place, s.status, s.client_id,
    coalesce(cc.name, u.raw_user_meta_data->>'name', split_part(u.email, '@', 1)), s.client_note
  from public.coach_slots s
  left join auth.users u on u.id = s.client_id
  left join public.coach_clients cc on cc.coach_id = s.coach_id and cc.client_id = s.client_id
  where s.coach_id = (select auth.uid()) and s.starts_at > now() - interval '1 day' and s.status <> 'abgesagt'
  order by s.starts_at limit 300;
$$;

-- Athlet: freie Termine meines Coaches + meine eigenen
create or replace function public.slots_client()
returns table (id bigint, starts_at timestamptz, minutes int, kind text, place text, status text, mine boolean, client_note text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.starts_at, s.minutes, s.kind, s.place, s.status, s.client_id = (select auth.uid()),
    case when s.client_id = (select auth.uid()) then s.client_note end
  from public.coach_slots s
  where s.coach_id in (select coach_id from public.coach_clients where client_id = (select auth.uid()))
    and s.starts_at > now() - interval '1 day'
    and (s.status = 'frei' or s.client_id = (select auth.uid()))
  order by s.starts_at limit 300;
$$;

-- Athlet: freien Termin buchen (atomar: nur wenn noch frei)
create or replace function public.slot_book(slot bigint, note text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.coach_slots set status = 'gebucht', client_id = auth.uid(), client_note = nullif(left(btrim(coalesce(note,'')), 500), ''), booked_at = now()
  where id = slot and status = 'frei' and starts_at > now()
    and coach_id in (select coach_id from public.coach_clients where client_id = auth.uid());
  return found;
end;
$$;

-- Athlet: Wunschtermin anfragen
create or replace function public.slot_request(starts timestamptz, mins int, kind text, note text default null)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare c uuid; new_id bigint;
begin
  select coach_id into c from public.coach_clients where client_id = auth.uid() order by created_at limit 1;
  if c is null then raise exception 'kein Coach'; end if;
  if (select count(*) from public.coach_slots where client_id = auth.uid() and status = 'anfrage') >= 5 then raise exception 'zu viele offene Anfragen'; end if;
  insert into public.coach_slots (coach_id, starts_at, minutes, kind, status, client_id, client_note, booked_at)
  values (c, starts, mins, kind, 'anfrage', auth.uid(), nullif(left(btrim(coalesce(note,'')), 500), ''), now())
  returning id into new_id;
  return new_id;
end;
$$;

-- Athlet: eigenen Termin absagen (gebuchter Termin wird wieder frei, Anfrage wird abgesagt)
create or replace function public.slot_cancel(slot bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.coach_slots set
    status = case when status = 'anfrage' then 'abgesagt' else 'frei' end,
    client_id = case when status = 'anfrage' then client_id else null end,
    client_note = case when status = 'anfrage' then client_note else null end
  where id = slot and client_id = auth.uid() and status in ('gebucht','anfrage');
  return found;
end;
$$;

revoke all on function public.my_coach() from public, anon;
revoke all on function public.slot_add(timestamptz, int, text, text) from public, anon;
revoke all on function public.slot_set(bigint, text) from public, anon;
revoke all on function public.slots_coach() from public, anon;
revoke all on function public.slots_client() from public, anon;
revoke all on function public.slot_book(bigint, text) from public, anon;
revoke all on function public.slot_request(timestamptz, int, text, text) from public, anon;
revoke all on function public.slot_cancel(bigint) from public, anon;
grant execute on function public.my_coach() to authenticated;
grant execute on function public.slot_add(timestamptz, int, text, text) to authenticated;
grant execute on function public.slot_set(bigint, text) to authenticated;
grant execute on function public.slots_coach() to authenticated;
grant execute on function public.slots_client() to authenticated;
grant execute on function public.slot_book(bigint, text) to authenticated;
grant execute on function public.slot_request(timestamptz, int, text, text) to authenticated;
grant execute on function public.slot_cancel(bigint) to authenticated;
