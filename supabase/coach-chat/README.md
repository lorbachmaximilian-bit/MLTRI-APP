# Chat: Athlet ↔ Coach und KI-Coach

App: Reiter „Chat“ in der unteren Leiste.
- Athlet mit Coach: Reiter „Coach“ (direkt mit Maximilian) und „KI-Coach“. Ohne Coach nur KI-Coach.
- Coach im eigenen Konto: Liste „Nachrichten deiner Athleten“ mit ungelesenen Nachrichten (RPC `coach_chat_inbox`), Tippen öffnet die Athleten-Ansicht direkt im Chat. Darunter sein eigener KI-Coach.
- Coach in der Athleten-Ansicht: schreibt im Coach-Chat als `from:"coach"`, sieht den KI-Chat nur lesend.

Daten (keine neue Tabelle, alles in `docs` im Konto des Athleten):
- `chat/<id>` = `{id, thread:"coach"|"ki", from:"me"|"coach"|"ki", text, ts}`, eine Nachricht pro Dokument (keine Schreibkonflikte).
- `chatread/me` = `{coach:<ts>, ki:<ts>}`, `chatread/coach` = `{ts}` → Punkt am Chat-Symbol und „Gelesen“.

Push: Trigger `notify_chat` (Migration `20261219_coach_chat.sql`): Athlet → Coach, Coach → Athlet, KI-Antwort → Athlet.

KI-Antworten: geplante Aufgabe nach `prompt.md` (mehrmals täglich: 7:36, 10:36, 13:36, 16:36, 19:36 Uhr, kein API-Key, läuft übers Abo). Schreibt nur `chat/<id>` mit `from:"ki"`, ändert nie den Plan.

Go-live: 1) Migration anwenden 2) PR mergen 3) KI-Aufgabe einrichten (eigene geplante Aufgabe oder Teil der stündlichen Feedback-Runde).
