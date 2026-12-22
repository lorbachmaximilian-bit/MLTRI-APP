-- Widerrufs- und Kündigungsbutton (§ 356a BGB seit 19.06.2026, § 312k BGB):
-- Erklärungen ohne Login, landen hier, Coach bekommt Push. Nichts wird gelöscht (Nachweis).
create table if not exists public.contract_notices (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('widerruf', 'kuendigung')),
  name text not null,
  email text not null,
  contract_ref text,
  term text,                 -- nur Kündigung: 'naechstmoeglich' oder 'ausserordentlich'
  reason text,               -- nur Kündigung (freiwillig); beim Widerruf wird kein Grund abgefragt
  user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  confirmed_at timestamptz   -- Coach hat die Eingangsbestätigung per E-Mail geschickt
);
alter table public.contract_notices enable row level security;
revoke all on public.contract_notices from anon, authenticated;

create or replace function public.contract_notice(kind text, name text, email text, contract_ref text default null, term text default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r public.contract_notices; co uuid;
begin
  if kind not in ('widerruf', 'kuendigung') then raise exception 'Art fehlt'; end if;
  if length(btrim(coalesce(name, ''))) < 3 then raise exception 'Name fehlt'; end if;
  if btrim(coalesce(email, '')) !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then raise exception 'E-Mail fehlt'; end if;
  if (select count(*) from public.contract_notices where created_at > now() - interval '1 hour') >= 30 then raise exception 'Zu viele Anfragen, bitte später nochmal'; end if;
  insert into public.contract_notices (kind, name, email, contract_ref, term, reason, user_id)
  values (kind, left(btrim(name), 100), left(lower(btrim(email)), 200), nullif(left(btrim(coalesce(contract_ref, '')), 200), ''),
    case when kind = 'kuendigung' then coalesce(nullif(term, ''), 'naechstmoeglich') end,
    case when kind = 'kuendigung' then nullif(left(btrim(coalesce(reason, '')), 500), '') end,
    auth.uid())
  returning * into r;
  select coach_id into co from public.coaching_settings where id = 1;
  begin
    perform public.notify_user(co, case when kind = 'widerruf' then 'Widerruf eingegangen' else 'Kündigung eingegangen' end,
      r.name || ' · bitte Eingangsbestätigung per E-Mail an ' || r.email, './');
  exception when others then null;
  end;
  return jsonb_build_object('id', r.id, 'at', r.created_at, 'kind', r.kind, 'name', r.name, 'email', r.email,
    'contract_ref', r.contract_ref, 'term', r.term);
end;
$$;

create or replace function public.contract_notices_coach()
returns setof public.contract_notices
language sql stable security definer set search_path = '' as $$
  select * from public.contract_notices
  where exists (select 1 from public.coaches where user_id = (select auth.uid()))
  order by created_at desc limit 500;
$$;

create or replace function public.contract_notice_confirmed(notice bigint)
returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.coaches where user_id = auth.uid()) then raise exception 'nur für Coaches'; end if;
  update public.contract_notices set confirmed_at = coalesce(confirmed_at, now()) where id = notice;
  return found;
end;
$$;

revoke all on function public.contract_notice(text, text, text, text, text, text) from public;
revoke all on function public.contract_notices_coach() from public, anon;
revoke all on function public.contract_notice_confirmed(bigint) from public, anon;
grant execute on function public.contract_notice(text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.contract_notices_coach() to authenticated;
grant execute on function public.contract_notice_confirmed(bigint) to authenticated;
