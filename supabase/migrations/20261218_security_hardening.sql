-- Sicherheits-Härtung (Scan 18.12.2026)
-- 1. Zeitplan für intervals-sync schickt das interne Secret mit; die Function nimmt Aufrufe
--    ohne Secret nur noch mit Login an (und dann nur fürs eigene Konto).
do $$
declare j bigint;
begin
  select jobid into j from cron.job where jobname = 'intervals-sync';
  if j is not null then
    perform cron.alter_job(j, command := $cmd$select net.http_post(
      url := 'https://ugfeawsptsrtthjevkha.supabase.co/functions/v1/intervals-sync',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'x-cron-secret', (select value from public.app_secrets where name = 'notify_secret')),
      body := '{}'::jsonb, timeout_milliseconds := 60000)$cmd$);
  end if;
end $$;

-- 2. Zweite Sicherung neben RLS: anon (nicht angemeldet) braucht keinen direkten Tabellenzugriff.
--    page_events wird nur über die Funktion track() beschrieben.
revoke all on public.docs, public.app_versions, public.page_events from anon;
revoke all on public.page_events from authenticated;
