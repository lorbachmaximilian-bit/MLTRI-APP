# Morgen-Update: Tagesform & Trainingsbereitschaft

Jeden Morgen bewertet der Coach (geplante Claude-Aufgabe, 5:47 bis 10:47 Uhr Berlin stündlich) die Tagesform
und schlägt Anpassungen für heute/morgen vor. Kein Anthropic-API-Key nötig, läuft über das Claude-Abo.
Den genauen Auftrag enthält `prompt.md`.

## Ablauf
1. Athlet füllt in der App den **Morgen-Check** aus (Kalender oben): Schlaf, Energie, Beine, Stimmung (1–5), Schmerzen (0–10), Notiz → `mcheck/<datum>`.
2. Sobald Check oder Garmin-Werte von heute da sind (spätestens 8:45 Uhr), schreibt der Coach `morning/<datum>`:
   Bereitschaftswert 0–100, Ampel, Text, Signale, Vorschläge.
3. Kommt der Check später oder kommen HRV/Schlaf nach, wird das Update überarbeitet (`rev`).
4. Vorschläge mit `apply` kann der Athlet mit **Übernehmen** direkt in den Plan schreiben (alte Einheit wird in
   `mcheck.applied` gemerkt, **rückgängig** möglich). Die Änderung geht über den intervals-Sync automatisch zur Uhr.

## Optional: Push
`supabase/migrations/20261218_morning_update.sql` legt einen Trigger an, der bei neuem `morning/`-Dokument eine
Push-Nachricht an den Athleten schickt.
