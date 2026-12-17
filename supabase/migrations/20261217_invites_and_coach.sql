-- Registrieren mit Einladungscode + Coach-Ansicht.

-- Einladungscodes: gehören einem Coach. Wer sich damit registriert, wird sein Kunde.
create table if not exists public.invite_codes (
  code text primary key,
  coach_id uuid not null references auth.users(id) on delete cascade,
  active boolean not null default true,
  uses int not null default 0,
  created_at timestamptz not null default now()
);
alter table public.invite_codes enable row level security;
revoke all on public.invite_codes from anon, authenticated;

-- Wer betreut wen
create table if not exists public.coach_clients (
  coach_id uuid not null references auth.users(id) on delete cascade,
  client_id uuid not null references auth.users(id) on delete cascade,
  name text,
  created_at timestamptz not null default now(),
  primary key (coach_id, client_id)
);
alter table public.coach_clients enable row level security;
revoke all on public.coach_clients from anon, authenticated;
create index if not exists coach_clients_client on public.coach_clients (client_id);

-- Hilfsfunktion für die Regeln: ist der angemeldete Nutzer Coach dieses Kunden?
create or replace function public.is_coach_of(client uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.coach_clients c where c.coach_id = (select auth.uid()) and c.client_id = client);
$$;
revoke all on function public.is_coach_of(uuid) from public, anon;
grant execute on function public.is_coach_of(uuid) to authenticated;

-- Coach darf die Daten seiner Kunden lesen und ändern (zusätzlich zu "eigene lesen/ändern/löschen").
create policy "docs: Coach liest Kunden" on public.docs for select to authenticated
  using ((select public.is_coach_of(user_id)));
create policy "docs: Coach legt bei Kunden an" on public.docs for insert to authenticated
  with check ((select public.is_coach_of(user_id)));
create policy "docs: Coach ändert bei Kunden" on public.docs for update to authenticated
  using ((select public.is_coach_of(user_id))) with check ((select public.is_coach_of(user_id)));

-- Für die App: meine Kunden (nur für Coaches gefüllt)
create or replace function public.my_clients()
returns table (id uuid, name text, email text, since timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select c.client_id, coalesce(c.name, u.raw_user_meta_data->>'name', split_part(u.email, '@', 1)), u.email::text, c.created_at
  from public.coach_clients c join auth.users u on u.id = c.client_id
  where c.coach_id = (select auth.uid())
  order by 2;
$$;

-- Für die App: bin ich Coach? + mein aktueller Einladungscode
create or replace function public.coach_info()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'coach', exists (select 1 from public.coaches where user_id = (select auth.uid())),
    'code', (select code from public.invite_codes where coach_id = (select auth.uid()) and active order by created_at desc limit 1)
  );
$$;

-- Neuen Einladungscode erzeugen (alte werden ungültig). Nur für Coaches.
create or replace function public.new_invite_code()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c text;
  alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  i int;
begin
  if not exists (select 1 from public.coaches where user_id = auth.uid()) then
    raise exception 'nur für Coaches';
  end if;
  update public.invite_codes set active = false where coach_id = auth.uid();
  loop
    c := 'TRI-';
    for i in 1..6 loop
      c := c || substr(alphabet, 1 + floor(random() * length(alphabet))::int, 1);
    end loop;
    exit when not exists (select 1 from public.invite_codes where code = c);
  end loop;
  insert into public.invite_codes (code, coach_id) values (c, auth.uid());
  return c;
end;
$$;

revoke all on function public.my_clients() from public, anon;
revoke all on function public.coach_info() from public, anon;
revoke all on function public.new_invite_code() from public, anon;
grant execute on function public.my_clients() to authenticated;
grant execute on function public.coach_info() to authenticated;
grant execute on function public.new_invite_code() to authenticated;
