-- Coaching-Ausbau: Coach-Übersicht, Weiterempfehlung, Vertrag digital, Bezahl-Links, Push-Benachrichtigungen.
-- Check-ins (docs checkin/<Montag>) und Leistungstests (settings/profile.tests) brauchen keine eigenen Tabellen.

------------------------------------------------------------------------------------------------
-- 2) Weiterempfehlung: jeder Athlet hat einen Code, ?ref=CODE auf coaching.html
------------------------------------------------------------------------------------------------
create table if not exists public.ref_codes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  code text unique not null,
  created_at timestamptz not null default now()
);
alter table public.ref_codes enable row level security;
revoke all on public.ref_codes from anon, authenticated;

alter table public.coaching_signups add column if not exists ref_code text;
alter table public.coaching_signups add column if not exists referred_by uuid references auth.users(id) on delete set null;
alter table public.coaching_signups add column if not exists ref_reward boolean not null default false; -- Gratis-Monat für den Werber gutgeschrieben

create or replace function public.my_ref()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare c text; alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; i int;
begin
  if auth.uid() is null then raise exception 'nicht angemeldet'; end if;
  select code into c from public.ref_codes where user_id = auth.uid();
  if c is null then
    loop
      c := '';
      for i in 1..6 loop c := c || substr(alphabet, 1 + floor(random() * length(alphabet))::int, 1); end loop;
      exit when not exists (select 1 from public.ref_codes where code = c);
    end loop;
    insert into public.ref_codes (user_id, code) values (auth.uid(), c);
  end if;
  return jsonb_build_object('code', c,
    'signups', (select count(*) from public.coaching_signups where referred_by = auth.uid()),
    'active', (select count(*) from public.coaching_signups where referred_by = auth.uid() and status = 'aktiv'),
    'rewards', (select count(*) from public.coaching_signups where referred_by = auth.uid() and ref_reward));
end;
$$;

-- Coach: Prämie (Gratis-Monat für den Werber) als gutgeschrieben markieren
create or replace function public.set_ref_reward(signup bigint, val boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.coaching_signups set ref_reward = val where id = signup and coach_id = auth.uid();
  return found;
end;
$$;

-- Anmeldungen inkl. Werber-Name (ersetzt die Rückgabe für die App; my_signups bleibt)
create or replace function public.my_signups2()
returns table (s jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object('referrer_name',
    (select coalesce(cc.name, u.raw_user_meta_data->>'name', split_part(u.email,'@',1)) from auth.users u
      left join public.coach_clients cc on cc.client_id = u.id and cc.coach_id = x.coach_id where u.id = x.referred_by))
  from public.coaching_signups x where x.coach_id = (select auth.uid()) order by x.created_at desc limit 200;
$$;

------------------------------------------------------------------------------------------------
-- 2b) Anmeldung speichert den Werber
------------------------------------------------------------------------------------------------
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
  ref uuid;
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
  select user_id into ref from public.ref_codes where code = upper(btrim(coalesce(s->>'ref_code','')));
  insert into public.coaching_signups (ref_code, referred_by, coach_id, user_id, name, email, phone, package, months, fueling_addon, extras,
    goal, race_date, level, hours, devices, message, price_note, promo, founding, terms_accepted_at, early_start)
  values (nullif(upper(btrim(coalesce(s->>'ref_code',''))),''), ref, cfg.coach_id, nullif(s->>'user_id','')::uuid, s->>'name', s->>'email', nullif(s->>'phone',''), s->>'package',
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

------------------------------------------------------------------------------------------------
-- 3) Vertrag digital + 4) Bezahl-Links
------------------------------------------------------------------------------------------------
alter table public.coaching_settings add column if not exists payment_links jsonb not null default '{}'::jsonb;

create table if not exists public.coach_contracts (
  id bigint generated always as identity primary key,
  coach_id uuid not null references auth.users(id) on delete cascade,
  client_id uuid not null references auth.users(id) on delete cascade,
  signup_id bigint references public.coaching_signups(id) on delete set null,
  package text not null,
  months int,
  price_month numeric,
  fueling_addon boolean not null default false,
  start_date date,
  promo_note text,
  body text not null,                 -- vollständiger Vertragstext, wie er dem Athleten gezeigt wurde
  payment_link text,
  status text not null default 'offen' check (status in ('offen','bestaetigt','zurueckgezogen')),
  sent_at timestamptz not null default now(),
  confirmed_at timestamptz,
  confirmed_name text,
  early_start boolean not null default false,
  paid boolean not null default false
);
alter table public.coach_contracts enable row level security;
revoke all on public.coach_contracts from anon, authenticated;
create index if not exists coach_contracts_client on public.coach_contracts (client_id, sent_at desc);

create or replace function public.contract_send(c jsonb)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare new_id bigint; cl uuid := (c->>'client_id')::uuid;
begin
  if not public.is_coach_of(cl) then raise exception 'kein Kunde von dir'; end if;
  update public.coach_contracts set status = 'zurueckgezogen' where client_id = cl and coach_id = auth.uid() and status = 'offen';
  insert into public.coach_contracts (coach_id, client_id, signup_id, package, months, price_month, fueling_addon, start_date, promo_note, body, payment_link)
  values (auth.uid(), cl, nullif(c->>'signup_id','')::bigint, c->>'package', nullif(c->>'months','')::int, nullif(c->>'price_month','')::numeric,
    coalesce((c->>'fueling_addon')::boolean, false), nullif(c->>'start_date','')::date, nullif(c->>'promo_note',''), c->>'body', nullif(c->>'payment_link',''))
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.contracts_coach()
returns setof public.coach_contracts
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.coach_contracts where coach_id = (select auth.uid()) and status <> 'zurueckgezogen' order by sent_at desc limit 200;
$$;

create or replace function public.contract_set_paid(contract bigint, val boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.coach_contracts set paid = val where id = contract and coach_id = auth.uid();
  return found;
end;
$$;

create or replace function public.contract_mine()
returns setof public.coach_contracts
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.coach_contracts where client_id = (select auth.uid()) and status <> 'zurueckgezogen' order by sent_at desc limit 5;
$$;

create or replace function public.contract_confirm(contract bigint, full_name text, early boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if length(btrim(coalesce(full_name,''))) < 3 then raise exception 'Name fehlt'; end if;
  update public.coach_contracts set status = 'bestaetigt', confirmed_at = now(), confirmed_name = left(btrim(full_name), 100), early_start = coalesce(early, false)
  where id = contract and client_id = auth.uid() and status = 'offen';
  return found;
end;
$$;

create or replace function public.payment_links_get()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select payment_links from public.coaching_settings where id = 1 and coach_id = (select auth.uid());
$$;

create or replace function public.payment_links_set(links jsonb)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.coaching_settings set payment_links = coalesce(links, '{}'::jsonb) where id = 1 and coach_id = auth.uid();
  return found;
end;
$$;

------------------------------------------------------------------------------------------------
-- 5) Push-Benachrichtigungen (Web Push). Schlüssel stehen in app_secrets (nur service_role).
------------------------------------------------------------------------------------------------
create table if not exists public.app_secrets (name text primary key, value text not null);
alter table public.app_secrets enable row level security;
revoke all on public.app_secrets from anon, authenticated;

create table if not exists public.push_subs (
  endpoint text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
alter table public.push_subs enable row level security;
revoke all on public.push_subs from anon, authenticated;
create index if not exists push_subs_user on public.push_subs (user_id);

create or replace function public.push_subscribe(sub jsonb)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'nicht angemeldet'; end if;
  insert into public.push_subs (endpoint, user_id, p256dh, auth)
  values (sub->>'endpoint', auth.uid(), sub->'keys'->>'p256dh', sub->'keys'->>'auth')
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
  return true;
end;
$$;

create or replace function public.push_status()
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::int from public.push_subs where user_id = (select auth.uid());
$$;

-- Benachrichtigung verschicken (über die Edge Function notify). Nur intern aus Triggern.
create or replace function public.notify_user(target uuid, title text, body text, url text default './')
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare sec text; fn text;
begin
  if target is null or not exists (select 1 from public.push_subs where user_id = target) then return; end if;
  select value into sec from public.app_secrets where name = 'notify_secret';
  select value into fn from public.app_secrets where name = 'notify_url';
  if sec is null or fn is null then return; end if;
  perform net.http_post(url := fn, body := jsonb_build_object('user', target, 'title', title, 'body', body, 'url', url),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', sec));
exception when others then null; -- Benachrichtigung darf nie die eigentliche Aktion verhindern
end;
$$;
revoke all on function public.notify_user(uuid, text, text, text) from public, anon, authenticated;

create or replace function public.trg_notify_signup()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.notify_user(new.coach_id, 'Neue Coaching-Anmeldung',
    new.name || ' · ' || case new.package when 'online' then 'Online-Coaching' when 'fueling' then 'Fueling' else 'Renntag-Paket' end
    || coalesce(' · ' || new.months || ' Monate', ''), './');
  return new;
end;
$$;
create or replace trigger notify_signup after insert on public.coaching_signups for each row execute function public.trg_notify_signup();

create or replace function public.trg_notify_slot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare who text; kindtxt text; t text;
begin
  kindtxt := case new.kind when 'erstgespraech' then 'Erstgespräch' when 'training' then 'Personal Training' else 'Call' end;
  t := to_char(new.starts_at at time zone 'Europe/Berlin', 'DD.MM. HH24:MI');
  select coalesce(cc.name, u.raw_user_meta_data->>'name', split_part(u.email,'@',1)) into who
    from auth.users u left join public.coach_clients cc on cc.client_id = u.id and cc.coach_id = new.coach_id where u.id = coalesce(new.client_id, old.client_id);
  if tg_op = 'INSERT' and new.status = 'anfrage' then
    perform public.notify_user(new.coach_id, 'Terminanfrage', coalesce(who,'') || ' · ' || kindtxt || ' · ' || t, './');
  elsif tg_op = 'UPDATE' and new.status = 'gebucht' and old.status = 'frei' then
    perform public.notify_user(new.coach_id, 'Termin gebucht', coalesce(who,'') || ' · ' || kindtxt || ' · ' || t, './');
  elsif tg_op = 'UPDATE' and new.status = 'gebucht' and old.status = 'anfrage' then
    perform public.notify_user(new.client_id, 'Termin bestätigt', kindtxt || ' · ' || t, './');
  elsif tg_op = 'UPDATE' and new.status = 'abgesagt' and old.status = 'anfrage' and new.client_id is not null and auth.uid() = new.coach_id then
    perform public.notify_user(new.client_id, 'Terminanfrage abgelehnt', kindtxt || ' · ' || t || '. Bitte einen anderen Termin wählen.', './');
  elsif tg_op = 'UPDATE' and new.status = 'frei' and old.status = 'gebucht' and auth.uid() = old.client_id then
    perform public.notify_user(new.coach_id, 'Termin abgesagt', coalesce(who,'') || ' · ' || kindtxt || ' · ' || t, './');
  end if;
  return new;
end;
$$;
create or replace trigger notify_slot after insert or update on public.coach_slots for each row execute function public.trg_notify_slot();

create or replace function public.trg_notify_contract()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare who text;
begin
  if tg_op = 'INSERT' then
    perform public.notify_user(new.client_id, 'Dein Coaching-Vertrag', 'Bitte in der App prüfen und bestätigen.', './');
  elsif new.status = 'bestaetigt' and old.status = 'offen' then
    perform public.notify_user(new.coach_id, 'Vertrag bestätigt', coalesce(new.confirmed_name,'') || ' hat den Coaching-Vertrag bestätigt.', './');
  end if;
  return new;
end;
$$;
create or replace trigger notify_contract after insert or update on public.coach_contracts for each row execute function public.trg_notify_contract();

-- Check-in eines Athleten → Coach; Antwort auf Coach-Feedback → Coach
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
  if co is null or auth.uid() is distinct from new.user_id then return new; end if; -- nur wenn der Athlet selbst schreibt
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
create or replace trigger notify_docs after insert or update on public.docs for each row execute function public.trg_notify_docs();

------------------------------------------------------------------------------------------------
-- 1) Coach-Übersicht
------------------------------------------------------------------------------------------------
create or replace function public.coach_overview()
returns table (id uuid, name text, email text, since timestamptz,
  week_planned int, week_done int, last_log date, fb_for_coach int, fb_open_q int,
  questionnaire boolean, checkin jsonb, contract text, next_slot timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  with me as (select (select auth.uid()) uid),
  wk as (select date_trunc('week', (now() at time zone 'Europe/Berlin'))::date mon),
  cl as (select c.client_id, c.name, c.created_at from public.coach_clients c, me where c.coach_id = me.uid)
  select cl.client_id,
    coalesce(cl.name, u.raw_user_meta_data->>'name', split_part(u.email, '@', 1)),
    u.email::text, cl.created_at,
    coalesce((select sum(jsonb_array_length(coalesce(d.data->'sessions','[]'::jsonb)))::int from public.docs d, wk
      where d.user_id = cl.client_id and d.collection = 'plan' and not d.deleted
        and split_part(d.path,'/',2) between wk.mon::text and (wk.mon + 6)::text), 0),
    coalesce((select count(*)::int from public.docs d, wk, jsonb_array_elements(coalesce(d.data->'sessions','[]'::jsonb)) s
      where d.user_id = cl.client_id and d.collection = 'plan' and not d.deleted
        and split_part(d.path,'/',2) between wk.mon::text and (wk.mon + 6)::text and (s->>'done')::boolean), 0),
    (select max((d.data->>'date'))::date from public.docs d where d.user_id = cl.client_id and d.collection = 'log' and not d.deleted and d.data->>'date' ~ '^\d{4}-\d{2}-\d{2}$'),
    (select count(*)::int from public.docs d where d.user_id = cl.client_id and d.collection = 'sessfb' and not d.deleted and d.data->'msgs'->-1->>'from' = 'me'),
    (select count(*)::int from public.docs d where d.user_id = cl.client_id and d.collection = 'sessfb' and not d.deleted
      and d.data->'msgs'->-1->>'from' = 'coach' and jsonb_array_length(coalesce(d.data->'msgs'->-1->'questions','[]'::jsonb)) > 0),
    exists (select 1 from public.docs d where d.user_id = cl.client_id and d.path = 'coaching/fragebogen' and not d.deleted and d.data->>'sent' is not null),
    (select d.data || jsonb_build_object('week', split_part(d.path,'/',2)) from public.docs d where d.user_id = cl.client_id and d.collection = 'checkin' and not d.deleted order by d.path desc limit 1),
    (select k.status from public.coach_contracts k where k.client_id = cl.client_id order by k.sent_at desc limit 1),
    (select min(s.starts_at) from public.coach_slots s where s.client_id = cl.client_id and s.status in ('gebucht','anfrage') and s.starts_at > now())
  from cl join auth.users u on u.id = cl.client_id
  order by 2;
$$;

------------------------------------------------------------------------------------------------
-- Rechte
------------------------------------------------------------------------------------------------
revoke all on function public.coach_overview() from public, anon;
revoke all on function public.my_ref() from public, anon;
revoke all on function public.set_ref_reward(bigint, boolean) from public, anon;
revoke all on function public.my_signups2() from public, anon;
revoke all on function public.contract_send(jsonb) from public, anon;
revoke all on function public.contracts_coach() from public, anon;
revoke all on function public.contract_set_paid(bigint, boolean) from public, anon;
revoke all on function public.contract_mine() from public, anon;
revoke all on function public.contract_confirm(bigint, text, boolean) from public, anon;
revoke all on function public.payment_links_get() from public, anon;
revoke all on function public.payment_links_set(jsonb) from public, anon;
revoke all on function public.push_subscribe(jsonb) from public, anon;
revoke all on function public.push_status() from public, anon;
revoke all on function public.trg_notify_signup() from public, anon, authenticated;
revoke all on function public.trg_notify_slot() from public, anon, authenticated;
revoke all on function public.trg_notify_contract() from public, anon, authenticated;
revoke all on function public.trg_notify_docs() from public, anon, authenticated;
grant execute on function public.coach_overview() to authenticated;
grant execute on function public.my_ref() to authenticated;
grant execute on function public.set_ref_reward(bigint, boolean) to authenticated;
grant execute on function public.my_signups2() to authenticated;
grant execute on function public.contract_send(jsonb) to authenticated;
grant execute on function public.contracts_coach() to authenticated;
grant execute on function public.contract_set_paid(bigint, boolean) to authenticated;
grant execute on function public.contract_mine() to authenticated;
grant execute on function public.contract_confirm(bigint, text, boolean) to authenticated;
grant execute on function public.payment_links_get() to authenticated;
grant execute on function public.payment_links_set(jsonb) to authenticated;
grant execute on function public.push_subscribe(jsonb) to authenticated;
grant execute on function public.push_status() to authenticated;

-- Go-live (NICHT im Repo, wird einmalig gesetzt): app_secrets notify_secret, notify_url, vapid_public, vapid_private

------------------------------------------------------------------------------------------------
-- 6) Rechnungen (GoBD): fortlaufende Nummer ohne Lücken, nach dem Ausstellen unveränderbar,
--    Korrektur nur per Storno-Rechnung, Aufbewahrung 10 Jahre (kein Löschen).
------------------------------------------------------------------------------------------------
alter table public.coach_contracts add column if not exists billing_address text;

create table if not exists public.invoice_counters (
  coach_id uuid not null references auth.users(id) on delete restrict,
  year int not null,
  last int not null default 0,
  primary key (coach_id, year)
);
alter table public.invoice_counters enable row level security;
revoke all on public.invoice_counters from anon, authenticated;

create table if not exists public.invoices (
  id bigint generated always as identity primary key,
  coach_id uuid not null references auth.users(id) on delete restrict,
  client_id uuid references auth.users(id) on delete set null,
  contract_id bigint references public.coach_contracts(id) on delete set null,
  number text not null unique,
  issue_date date not null,
  service_from date,
  service_to date,
  seller jsonb not null,              -- Name, Anschrift, Steuernummer zum Zeitpunkt der Ausstellung
  buyer_name text not null,
  buyer_address text,
  items jsonb not null,               -- [{text, qty, price}]
  total numeric not null,
  note text,                          -- z. B. Hinweis § 19 UStG
  cancels bigint references public.invoices(id), -- Storno-Rechnung zu …
  cancelled_by bigint references public.invoices(id),
  paid_at date,
  pay_method text,
  created_at timestamptz not null default now()
);
alter table public.invoices enable row level security;
revoke all on public.invoices from anon, authenticated;
create index if not exists invoices_coach on public.invoices (coach_id, issue_date desc);
create index if not exists invoices_client on public.invoices (client_id, issue_date desc);

-- Unveränderbar: nur Zahlungsdatum/-art und der Storno-Verweis dürfen sich ändern, Löschen ist verboten.
create or replace function public.trg_invoice_lock()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then raise exception 'Rechnungen dürfen nicht gelöscht werden (GoBD). Bitte stornieren.'; end if;
  if (new.number, new.issue_date, new.seller, new.buyer_name, new.buyer_address, new.items, new.total, new.note, new.coach_id, new.client_id, new.cancels, new.service_from, new.service_to)
     is distinct from (old.number, old.issue_date, old.seller, old.buyer_name, old.buyer_address, old.items, old.total, old.note, old.coach_id, old.client_id, old.cancels, old.service_from, old.service_to) then
    raise exception 'Rechnungen sind nach dem Ausstellen unveränderbar (GoBD). Bitte stornieren und neu ausstellen.';
  end if;
  if old.cancelled_by is not null and new.cancelled_by is distinct from old.cancelled_by then raise exception 'Storno-Verweis ist fest.'; end if;
  return new;
end;
$$;
create or replace trigger invoice_lock before update or delete on public.invoices for each row execute function public.trg_invoice_lock();

-- Stammdaten des Coaches für Rechnungen (Name, Anschrift, Steuernummer, Bank)
alter table public.coaching_settings add column if not exists seller jsonb not null default '{}'::jsonb;

create or replace function public.seller_get()
returns jsonb language sql stable security definer set search_path = '' as $$
  select seller from public.coaching_settings where id = 1 and coach_id = (select auth.uid());
$$;
create or replace function public.seller_set(v jsonb)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  update public.coaching_settings set seller = coalesce(v, '{}'::jsonb) where id = 1 and coach_id = auth.uid();
  return found;
end;
$$;

create or replace function public.invoice_create(v jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare y int; n int; num text; total numeric; s jsonb; new_id bigint; cl uuid := nullif(v->>'client_id','')::uuid; d date := coalesce(nullif(v->>'issue_date','')::date, (now() at time zone 'Europe/Berlin')::date);
begin
  if not exists (select 1 from public.coaches where user_id = auth.uid()) then raise exception 'nur für Coaches'; end if;
  if cl is not null and not public.is_coach_of(cl) then raise exception 'kein Kunde von dir'; end if;
  if d > (now() at time zone 'Europe/Berlin')::date + 1 then raise exception 'Rechnungsdatum liegt in der Zukunft'; end if;
  select seller into s from public.coaching_settings where id = 1 and coach_id = auth.uid();
  if s is null or coalesce(s->>'name','') = '' or coalesce(s->>'address','') = '' or coalesce(s->>'tax_no','') = '' then
    raise exception 'Bitte zuerst Name, Anschrift und Steuernummer unter Rechnungsdaten eintragen.';
  end if;
  select coalesce(sum((i->>'qty')::numeric * (i->>'price')::numeric), 0) into total from jsonb_array_elements(v->'items') i;
  if total = 0 then raise exception 'Rechnung ohne Betrag'; end if;
  y := extract(year from d)::int;
  insert into public.invoice_counters (coach_id, year, last) values (auth.uid(), y, 1)
    on conflict (coach_id, year) do update set last = public.invoice_counters.last + 1
    returning last into n;
  num := 'ML-' || y || '-' || lpad(n::text, 4, '0');
  insert into public.invoices (coach_id, client_id, contract_id, number, issue_date, service_from, service_to, seller, buyer_name, buyer_address, items, total, note)
  values (auth.uid(), cl, nullif(v->>'contract_id','')::bigint, num, d, nullif(v->>'service_from','')::date, nullif(v->>'service_to','')::date,
    s, btrim(v->>'buyer_name'), nullif(btrim(coalesce(v->>'buyer_address','')),''), v->'items', total,
    coalesce(nullif(v->>'note',''), 'Gemäß § 19 UStG wird keine Umsatzsteuer berechnet.'))
  returning id into new_id;
  return jsonb_build_object('id', new_id, 'number', num);
end;
$$;

-- Storno: erzeugt eine Gegenrechnung mit negativem Betrag und neuer Nummer
create or replace function public.invoice_cancel(inv bigint, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare o public.invoices; y int; n int; num text; new_id bigint; d date := (now() at time zone 'Europe/Berlin')::date;
begin
  select * into o from public.invoices where id = inv and coach_id = auth.uid() for update;
  if not found then raise exception 'Rechnung nicht gefunden'; end if;
  if o.cancelled_by is not null or o.cancels is not null then raise exception 'schon storniert bzw. selbst ein Storno'; end if;
  y := extract(year from d)::int;
  insert into public.invoice_counters (coach_id, year, last) values (auth.uid(), y, 1)
    on conflict (coach_id, year) do update set last = public.invoice_counters.last + 1
    returning last into n;
  num := 'ML-' || y || '-' || lpad(n::text, 4, '0');
  insert into public.invoices (coach_id, client_id, contract_id, number, issue_date, service_from, service_to, seller, buyer_name, buyer_address, items, total, note, cancels)
  values (o.coach_id, o.client_id, o.contract_id, num, d, o.service_from, o.service_to, o.seller, o.buyer_name, o.buyer_address,
    (select jsonb_agg(i || jsonb_build_object('price', -((i->>'price')::numeric))) from jsonb_array_elements(o.items) i), -o.total,
    'Storno zu Rechnung ' || o.number || coalesce('. Grund: ' || nullif(btrim(reason),''), '') || '. ' || coalesce(o.note,''), o.id)
  returning id into new_id;
  update public.invoices set cancelled_by = new_id where id = o.id;
  return jsonb_build_object('id', new_id, 'number', num);
end;
$$;

create or replace function public.invoice_paid(inv bigint, paid date, method text)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  update public.invoices set paid_at = paid, pay_method = nullif(btrim(coalesce(method,'')),'') where id = inv and coach_id = auth.uid();
  return found;
end;
$$;

create or replace function public.invoices_coach(yr int default null)
returns setof public.invoices language sql stable security definer set search_path = '' as $$
  select * from public.invoices where coach_id = (select auth.uid()) and (yr is null or extract(year from issue_date) = yr) order by issue_date desc, number desc limit 2000;
$$;

create or replace function public.invoices_mine()
returns setof public.invoices language sql stable security definer set search_path = '' as $$
  select * from public.invoices where client_id = (select auth.uid()) order by issue_date desc limit 200;
$$;

-- Rechnungsanschrift beim Bestätigen des Vertrags
create or replace function public.contract_confirm2(contract bigint, full_name text, early boolean, address text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if length(btrim(coalesce(full_name,''))) < 3 then raise exception 'Name fehlt'; end if;
  if length(btrim(coalesce(address,''))) < 8 then raise exception 'Anschrift fehlt'; end if;
  update public.coach_contracts set status = 'bestaetigt', confirmed_at = now(), confirmed_name = left(btrim(full_name), 100),
    early_start = coalesce(early, false), billing_address = left(btrim(address), 300)
  where id = contract and client_id = auth.uid() and status = 'offen';
  return found;
end;
$$;

revoke all on function public.seller_get() from public, anon;
revoke all on function public.seller_set(jsonb) from public, anon;
revoke all on function public.invoice_create(jsonb) from public, anon;
revoke all on function public.invoice_cancel(bigint, text) from public, anon;
revoke all on function public.invoice_paid(bigint, date, text) from public, anon;
revoke all on function public.invoices_coach(int) from public, anon;
revoke all on function public.invoices_mine() from public, anon;
revoke all on function public.contract_confirm2(bigint, text, boolean, text) from public, anon;
grant execute on function public.seller_get() to authenticated;
grant execute on function public.seller_set(jsonb) to authenticated;
grant execute on function public.invoice_create(jsonb) to authenticated;
grant execute on function public.invoice_cancel(bigint, text) to authenticated;
grant execute on function public.invoice_paid(bigint, date, text) to authenticated;
grant execute on function public.invoices_coach(int) to authenticated;
grant execute on function public.invoices_mine() to authenticated;
grant execute on function public.contract_confirm2(bigint, text, boolean, text) to authenticated;
