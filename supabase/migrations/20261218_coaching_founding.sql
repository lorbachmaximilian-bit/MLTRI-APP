-- Aktion in zwei Stufen (Wunsch 17.12.2026):
--   1) die ersten 5 Anmeldungen mit mind. 6 Monaten Laufzeit: 1 Monat gratis
--   2) die nächsten 10 Anmeldungen (Online- oder Fueling-Coaching): Founding-Athletes-Rabatt 15 % auf die ersten 3 Monate
-- Nicht kombinierbar: jede Anmeldung bekommt höchstens eins von beidem.

alter table public.coaching_settings
  add column if not exists founding_active boolean not null default true,
  add column if not exists founding_title text not null default 'Founding Athletes: 15 % Rabatt',
  add column if not exists founding_text text not null default 'Die nächsten 10 Anmeldungen bekommen 15 % Rabatt auf die ersten 3 Monate.',
  add column if not exists founding_slots int not null default 10,
  add column if not exists founding_percent int not null default 15,
  add column if not exists founding_months int not null default 3;
alter table public.coaching_signups add column if not exists founding boolean not null default false;

-- Datenschritt (von Maximilian im SQL Editor ausgeführt, nicht Teil der Migration):
--   update public.coaching_settings set promo_slots = 5, promo_text = 'Die ersten 5 Anmeldungen über die App bekommen bei einer Laufzeit ab 6 Monaten einen Monat gratis.' where id = 1;
--   delete from public.coaching_signups where email = 'claude-test@example.com';

create or replace function public.coaching_promo()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with s as (select * from public.coaching_settings where id = 1),
  c as (select count(*) filter (where promo and status <> 'abgesagt') g, count(*) filter (where founding and status <> 'abgesagt') f from public.coaching_signups),
  t as (select s.*, greatest(0, s.promo_slots - c.g) as g_left, greatest(0, s.founding_slots - c.f) as f_left,
     (s.promo_until is null or s.promo_until >= (now() at time zone 'Europe/Berlin')::date) as in_time from s, c)
  select coalesce((select
    case
      when t.in_time and t.promo_active and t.g_left > 0 then jsonb_build_object('active', true, 'kind', 'gratis',
        'title', t.promo_title, 'text', t.promo_text, 'slots', t.promo_slots, 'left', t.g_left, 'min_months', t.promo_min_months, 'until', t.promo_until,
        'next', case when t.founding_active and t.f_left > 0 then jsonb_build_object('title', t.founding_title, 'percent', t.founding_percent, 'months', t.founding_months, 'slots', t.founding_slots) end)
      when t.in_time and t.founding_active and t.f_left > 0 then jsonb_build_object('active', true, 'kind', 'founding',
        'title', t.founding_title, 'text', t.founding_text, 'slots', t.founding_slots, 'left', t.f_left, 'min_months', 0,
        'percent', t.founding_percent, 'months', t.founding_months, 'until', t.promo_until)
      else jsonb_build_object('active', false)
    end from t), '{"active":false}'::jsonb);
$$;
revoke all on function public.coaching_promo() from public;
grant execute on function public.coaching_promo() to anon, authenticated;

create or replace function public.coaching_signup_insert(s jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.coaching_settings;
  g_used int; f_used int;
  gets boolean := false;
  fnd boolean := false;
  new_id bigint;
  m int := coalesce((s->>'months')::int, 0);
begin
  select * into cfg from public.coaching_settings where id = 1 for update; -- sperrt: zwei gleichzeitige Anmeldungen bekommen nicht denselben Platz
  if found and (cfg.promo_until is null or cfg.promo_until >= (now() at time zone 'Europe/Berlin')::date)
     and s->>'package' in ('online', 'fueling') then
    select count(*) filter (where promo and status <> 'abgesagt'), count(*) filter (where founding and status <> 'abgesagt')
      into g_used, f_used from public.coaching_signups;
    if cfg.promo_active and g_used < cfg.promo_slots then
      gets := m >= cfg.promo_min_months;              -- Gratis-Stufe läuft noch: nur mit Mindestlaufzeit
      fnd := not gets and cfg.founding_active and f_used < cfg.founding_slots; -- kürzere Laufzeit: Founding-Rabatt
    elsif cfg.founding_active and f_used < cfg.founding_slots then
      fnd := true;
    end if;
  end if;
  insert into public.coaching_signups (coach_id, user_id, name, email, phone, package, months, fueling_addon, extras,
    goal, race_date, level, hours, devices, message, price_note, promo, founding, terms_accepted_at, early_start)
  values (cfg.coach_id, nullif(s->>'user_id','')::uuid, s->>'name', s->>'email', nullif(s->>'phone',''), s->>'package',
    nullif(s->>'months','')::int, coalesce((s->>'fueling_addon')::boolean, false),
    coalesce(array(select jsonb_array_elements_text(s->'extras')), '{}'),
    nullif(s->>'goal',''), nullif(s->>'race_date','')::date, nullif(s->>'level',''), nullif(s->>'hours',''),
    nullif(s->>'devices',''), nullif(s->>'message',''), s->>'price_note', gets, fnd, now(),
    coalesce((s->>'early_start')::boolean, false))
  returning id into new_id;
  return jsonb_build_object('id', new_id, 'promo', gets, 'founding', fnd,
    'percent', cfg.founding_percent, 'months', cfg.founding_months, 'coach_id', cfg.coach_id);
end;
$$;
revoke all on function public.coaching_signup_insert(jsonb) from public, anon, authenticated;
grant execute on function public.coaching_signup_insert(jsonb) to service_role;

-- my_signups liefert die neue Spalte founding automatisch mit (setof coaching_signups); neu anlegen, damit der Typ passt
create or replace function public.my_signups()
returns setof public.coaching_signups
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.coaching_signups where coach_id = (select auth.uid()) order by created_at desc limit 200;
$$;
