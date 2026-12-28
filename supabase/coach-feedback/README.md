# Coach-Feedback zu einzelnen Einheiten

Claude schreibt zu jeder erledigten Einheit im Tagebuch ein kurzes Feedback, stellt bei Bedarf Fragen
und antwortet, wenn der Athlet in der App zurückschreibt.

## Ablauf
- Eine geplante Claude-Aufgabe läuft mehrmals täglich (7:51, 10:51, 13:51, 16:51, 19:51 Uhr Berlin) mit dem Supabase-Connector.
  Den genauen Auftrag enthält `prompt.md`.
- Sie liest neue Tagebuch-Einträge (`log/...`) und offene Antworten und schreibt per SQL-Upsert in `docs`.
- Kein Anthropic-API-Key nötig, läuft über das Claude-Abo.

## Datenform: `sessfb/<log-id>`
```json
{ "logId": "lf110", "date": "2026-12-17", "sport": "swim", "title": "…",
  "msgs": [
    { "from": "coach", "text": "…", "questions": ["…"], "ts": "2026-12-17T21:00:00Z" },
    { "from": "me", "text": "Antwort des Athleten", "ts": "…" }
  ] }
```
- Neues Feedback nötig: Log-Eintrag ohne `sessfb`-Dokument.
- Antwort nötig: letzte Nachricht hat `from: "me"`.

## App
- Tagebuch → Reiter „Feedback“: oben Feedback zu Einheiten, darunter das Wochenfeedback.
- Erledigte Einheit im Kalender bzw. Tagebuch-Eintrag: Reiter „Einheit | Feedback“ mit Verlauf und Antwortfeld.
- Markierungen „Neues Feedback“ / „Frage an dich“ und Punkt am Tagebuch-Symbol (gelesen-Stand im Gerät).
- Athleten-Ansicht: Der Coach schreibt im Reiter „Feedback“ selbst (`from: "coach"`), der Athlet bekommt eine Push-Nachricht (Migration `20261228_coach_feedback_push.sql`).
