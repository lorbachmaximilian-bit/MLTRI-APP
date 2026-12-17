# Tri-App mit Supabase – Entwurf

Stand 17.12.2026: Supabase-Projekt mltri-app (Frankfurt) angelegt, Schema eingespielt. Auf diesem Branch ist der Lader schon index.html und die bisherige App app.html; live erst nach Merge in main.

## Idee in einem Satz
`index.html` auf GitHub Pages wird ein kleiner, fester **Lader**: Anmeldung, Datenabgleich mit Supabase, Offline-Cache. Die eigentliche App (heutige index.html) liegt als Text in der Tabelle `app_versions` und wird vom Lader gestartet. Neue App-Versionen spielt Claude per SQL ein, ohne GitHub-Upload.

## Datenmodell (`schema.sql`)
- **`docs`**: ein Dokument pro Zeile, Schlüssel `(user_id, path)`, Inhalt als `jsonb`. `path` ist genau der Pfad, den die App schon benutzt (`plan/2026-12-17`, `log/<id>`, `workouts/<id>`, `settings/profile`, `feedback/<id>`). Damit muss die App-Logik nicht umgebaut werden. Gelöscht wird weich (`deleted=true`), damit andere Geräte es erfahren. `updated_at` setzt der Server.
- **`app_versions`**: `version`, `html`, `notes`, `active`. Angemeldete Nutzer dürfen nur aktive Versionen lesen, schreiben kann nur Claude/Admin per SQL.
- **Row Level Security**: jeder sieht und ändert nur seine eigenen Zeilen. Das ist gleich die Grundlage für Coaching-Kunden. Für Coach-Zugriff kommt später eine Tabelle `coach_clients (coach_id, client_id)` und eine zusätzliche Lese-Policy dazu.

## Lader (`loader.html` → später `index.html`)
1. Anmeldung per **E-Mail-Code** (6 Ziffern statt Link, weil ein Link in der installierten PWA im Browser statt in der App aufgehen würde). `shouldCreateUser:false`: nur angelegte Konten können sich anmelden, Fremde nicht.
2. `window.claude.use("db")` bleibt dieselbe Schnittstelle wie heute. localStorage ist der Offline-Cache, jede Änderung geht in eine Warteschlange und wird zu Supabase hochgeladen, sobald Netz da ist.
3. Beim Start: Änderungen seit dem letzten Abgleich holen (max. 4 s warten, sonst offline weiter), danach Live-Abgleich über Supabase Realtime, plus erneutes Holen beim Zurückkehren in die App.
4. **Migration**: beim allerersten Abgleich lädt der Lader alle lokalen Einträge hoch, die der Server noch nicht kennt. Da die Daten auf dem Handy schon im localStorage derselben Adresse liegen, wandern die 177 Dokumente beim ersten Login automatisch nach Supabase.
5. App-Version: zuerst die gecachte starten, im Hintergrund prüfen, ob es eine neuere aktive Version gibt (nächster Start nutzt sie). Gibt es noch keine Version in Supabase, nimmt der Lader `app.html` aus dem Repo.

## Service Worker (`sw.js`)
Cacht Lader, Icons und die Supabase-Bibliothek; Anfragen an `*.supabase.co` werden nie gecacht.

## Einrichtung, Reihenfolge
1. Supabase-Projekt anlegen (Region EU, z. B. Frankfurt), `schema.sql` ausführen.
2. Auth: E-Mail-Anmeldung an, Registrierung aus; in der E-Mail-Vorlage „Magic Link“ `{{ .Token }}` einfügen, damit der Code in der Mail steht. Maximilians Konto einmal anlegen.
3. Projekt-URL und anon-Key in den Lader einsetzen.
4. Repo: heutige `index.html` → `app.html` (Shim bleibt drin, stört nicht), `loader.html` → `index.html`, neues `sw.js`.
5. Erste Version in `app_versions` einspielen und aktiv setzen.
6. Auf dem Handy: vorher Backup über den „Daten“-Knopf ziehen, dann App öffnen, anmelden, prüfen, dass alles da ist.

## Offene Punkte
- Konflikte: zuletzt geschrieben gewinnt, pro Dokument. Reicht für eine Person mit zwei Geräten.
- Sicherheit der App-Versionen: wer in `app_versions` schreiben kann, kann Code in der App ausführen. Deshalb kein Schreibrecht aus dem Browser.
- Ohne Supabase-Connector kann Claude die Schritte 1, 2 und 5 nicht selbst ausführen.
