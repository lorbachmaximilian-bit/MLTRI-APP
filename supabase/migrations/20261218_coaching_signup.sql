-- Coaching-Anmeldung direkt in der App (coaching.html) + Aktion "Die ersten N bekommen einen Gratis-Monat".
-- Anmeldungen kommen nur über die Edge Function coaching-signup (service_role) herein.
-- Der Coach sieht sie in der App (my_signups) und setzt den Status (set_signup_status).

-- Einstellungen: eine Zeile. Welcher Coach bekommt die Anmeldungen, welche Aktion läuft.
create table if not exists public.coaching_settings (
  id int primary key default 1 check (id = 1),
  coach_id uuid references auth.users(id) on delete set null,
  promo_active boolean not null default true,
  promo_title text not null default 'Launch-Aktion: 1 Monat gratis',
  promo_text text not null default 'Die ersten 10 Anmeldungen über die App bekommen bei einer Laufzeit ab 6 Monaten einen Monat gratis.',
  promo_slots int not null default 10,
  promo_min_months int not null default 6,
  promo_until date
);
alter table public.coaching_settings enable row level security;
revoke all on public.coaching_settings from anon, authenticated;

create table if not exists public.coaching_signups (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  coach_id uuid references auth.users(id) on delete set null,
  user_id uuid references auth.users(id) on delete set null,
  name text not null,
  email text not null,
  phone text,
  package text not null,          -- online | fueling | race
  months int,                     -- 3 | 6 | 12 (bei race: null)
  fueling_addon boolean not null default false,
  extras text[] not null default '{}',   -- z. B. {'vorort','renntag'}
  goal text,
  race_date date,
  level text,
  hours text,
  devices text,
  message text,
  price_note text,                -- Preis laut Auswahl zum Zeitpunkt der Anmeldung
  promo boolean not null default false,
  terms_accepted_at timestamptz not null,
  early_start boolean not null default false,  -- Beginn vor Ablauf der Widerrufsfrist gewünscht
  status text not null default 'neu' check (status in ('neu','gespraech','aktiv','abgesagt')),
  coach_note text
);
alter table public.coaching_signups enable row level security;
revoke all on public.coaching_signups from anon, authenticated;
create index if not exists coaching_signups_coach on public.coaching_signups (coach_id, created_at desc);
create unique index if not exists coaching_signups_email on public.coaching_signups (lower(email));

-- Öffentlich (auch ohne Anmeldung): läuft die Aktion, wie viele Plätze sind noch frei?
create or replace function public.coaching_promo()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select jsonb_build_object(
      'active', s.promo_active and (s.promo_until is null or s.promo_until >= (now() at time zone 'Europe/Berlin')::date)
                and s.promo_slots > (select count(*) from public.coaching_signups x where x.promo and x.status <> 'abgesagt'),
      'title', s.promo_title,
      'text', s.promo_text,
      'slots', s.promo_slots,
      'left', greatest(0, s.promo_slots - (select count(*) from public.coaching_signups x where x.promo and x.status <> 'abgesagt')),
      'min_months', s.promo_min_months,
      'until', s.promo_until)
    from public.coaching_settings s where s.id = 1), '{"active":false}'::jsonb);
$$;
revoke all on function public.coaching_promo() from public;
grant execute on function public.coaching_promo() to anon, authenticated;

-- Nur für die Edge Function: Anmeldung speichern und Aktionsplatz atomar vergeben.
create or replace function public.coaching_signup_insert(s jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.coaching_settings;
  used int;
  gets boolean := false;
  new_id bigint;
begin
  select * into cfg from public.coaching_settings where id = 1 for update; -- sperrt: zwei gleichzeitige Anmeldungen bekommen nicht denselben Platz
  if found and cfg.promo_active
     and (cfg.promo_until is null or cfg.promo_until >= (now() at time zone 'Europe/Berlin')::date)
     and coalesce((s->>'months')::int, 0) >= cfg.promo_min_months
     and s->>'package' in ('online', 'fueling') then
    select count(*) into used from public.coaching_signups where promo and status <> 'abgesagt';
    gets := used < cfg.promo_slots;
  end if;
  insert into public.coaching_signups (coach_id, user_id, name, email, phone, package, months, fueling_addon, extras,
    goal, race_date, level, hours, devices, message, price_note, promo, terms_accepted_at, early_start)
  values (cfg.coach_id, nullif(s->>'user_id','')::uuid, s->>'name', s->>'email', nullif(s->>'phone',''), s->>'package',
    nullif(s->>'months','')::int, coalesce((s->>'fueling_addon')::boolean, false),
    coalesce(array(select jsonb_array_elements_text(s->'extras')), '{}'),
    nullif(s->>'goal',''), nullif(s->>'race_date','')::date, nullif(s->>'level',''), nullif(s->>'hours',''),
    nullif(s->>'devices',''), nullif(s->>'message',''), s->>'price_note', gets, now(),
    coalesce((s->>'early_start')::boolean, false))
  returning id into new_id;
  return jsonb_build_object('id', new_id, 'promo', gets, 'coach_id', cfg.coach_id);
end;
$$;
revoke all on function public.coaching_signup_insert(jsonb) from public, anon, authenticated;
grant execute on function public.coaching_signup_insert(jsonb) to service_role;

-- Für den Coach in der App: seine Anmeldungen
create or replace function public.my_signups()
returns setof public.coaching_signups
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.coaching_signups where coach_id = (select auth.uid()) order by created_at desc limit 200;
$$;
revoke all on function public.my_signups() from public, anon;
grant execute on function public.my_signups() to authenticated;

create or replace function public.set_signup_status(signup bigint, new_status text, note text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new_status not in ('neu','gespraech','aktiv','abgesagt') then raise exception 'Status unbekannt'; end if;
  update public.coaching_signups set status = new_status, coach_note = coalesce(note, coach_note)
  where id = signup and coach_id = auth.uid();
  return found;
end;
$$;
revoke all on function public.set_signup_status(bigint, text, text) from public, anon;
grant execute on function public.set_signup_status(bigint, text, text) to authenticated;

-- Go-live: Coach eintragen (Maximilians Nutzer-ID aus coaches)
insert into public.coaching_settings (id, coach_id) select 1, user_id from public.coaches limit 1 on conflict (id) do nothing;
