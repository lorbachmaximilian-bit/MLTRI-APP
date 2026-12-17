-- Gemeinsame Workout-Bibliothek: die Workouts der Coaches sind für alle angemeldeten Nutzer lesbar.
-- Plan, Tagebuch, Profil usw. bleiben privat. Ändern kann jeder nur seine eigene Kopie.
create or replace function public.is_coach_user(u uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.coaches c where c.user_id = u);
$$;
revoke all on function public.is_coach_user(uuid) from public, anon;
grant execute on function public.is_coach_user(uuid) to authenticated;

create policy "docs: Bibliothek der Coaches lesen" on public.docs for select to authenticated
  using (path like 'workouts/%' and deleted = false and (select public.is_coach_user(user_id)));
