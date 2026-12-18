// intervals-sync: schickt die geplanten Einheiten der nächsten Tage an intervals.icu – für JEDEN Nutzer
// mit eigenem Schlüssel. intervals.icu gibt sie an Garmin Connect weiter, die Uhr holt sie sich von dort.
//
// Schlüssel: jeder Nutzer trägt seinen intervals.icu-Schlüssel in der App ein (Tabelle integrations,
// aus dem Browser nur schreibbar). Für Coaches (Tabelle coaches) ohne eigenen Eintrag gilt weiter das
// Secret INTERVALS_API_KEY.
// Aufruf: POST/GET .../functions/v1/intervals-sync
//   Zugriff: Zeitplan mit Header x-cron-secret (= app_secrets notify_secret) gleicht alle ab;
//   sonst nur mit Login (Bearer-Token) und nur das eigene Konto.
//   ?user=<uuid>  nur diesen Nutzer abgleichen (nur Zeitplan)
//   ?dry=1        nur anzeigen, nichts senden (nur mit Login, nur eigene Daten)
//   ?only=<id>    nur diese Einheit senden (external_id, z. B. mltri-2026-12-18-f111)
//   ?days=14      wie viele Tage ab heute
//   ?force=1      alles neu senden, auch wenn unverändert
//   ?inspect=1    Ergebnis von intervals.icu in docs sync/inspect ablegen
//   ?laps=1       Runden der Aktivitäten der letzten 3 Tage (neu) in die Tagebuch-Einträge schreiben
//   ?wellness_from=YYYY-MM-DD  Gesundheitsdaten ab diesem Tag holen (Nachladen der Historie)
// Außerdem: Gesundheitsdaten (Ruhepuls, HRV, Schlaf, Schritte …) der letzten 7 Tage → health/<datum>,
//   einmal am Tag die letzten 400 Tage (intervals.icu holt von Garmin höchstens ein Jahr Historie).
// Außerdem: fertige Aktivitäten (Garmin → intervals.icu) der letzten 3 Tage landen im Tagebuch (log/...).
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";
import { sportOf, toLaps, toLog, type Activity } from "./activities.ts";
import { toEvent, type IcuEvent, type Profile, type Session, type Workout } from "./convert.ts";

const API = "https://intervals.icu/api/v1/athlete/0";
const STATE = "sync/intervals";
const TZ = "Europe/Berlin";
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b, null, 2), { status, headers: { ...CORS, "Content-Type": "application/json" } });

const day = (d: Date) => new Intl.DateTimeFormat("en-CA", { timeZone: TZ }).format(d); // YYYY-MM-DD
const addDays = (iso: string, n: number) => {
  const d = new Date(iso + "T12:00:00Z");
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};
const hash = async (s: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s))))
    .slice(0, 8).map((b) => b.toString(16).padStart(2, "0")).join("");

type Opts = { dry: boolean; only: string; force: boolean; inspect: boolean; days: number; wellnessFrom: string; laps: boolean };

// Plan eines Nutzers als intervals.icu-Termine
async function buildEvents(sb: SupabaseClient, uid: string, from: string, to: string, doneIds?: Set<string>): Promise<IcuEvent[]> {
  const { data: prof } = await sb.from("docs").select("data").eq("user_id", uid).eq("path", "settings/profile").maybeSingle();
  const profile = (prof?.data || {}) as Profile;
  const { data: plans, error: e2 } = await sb.from("docs").select("path,data")
    .eq("user_id", uid).eq("deleted", false)
    .gte("path", `plan/${from}`).lte("path", `plan/${to}`);
  if (e2) throw e2;

  const ids = new Set<string>();
  for (const p of plans || []) for (const s of (p.data?.sessions || []) as Session[]) if (s.workoutId) ids.add(s.workoutId);
  const workouts: Record<string, Workout> = {};
  if (ids.size) {
    const { data: ws, error: e3 } = await sb.from("docs").select("data")
      .eq("user_id", uid).in("path", [...ids].map((i) => `workouts/${i}`));
    if (e3) throw e3;
    for (const w of ws || []) if (w.data?.id) workouts[w.data.id] = w.data;
  }

  const events: IcuEvent[] = [];
  for (const p of plans || []) {
    const date = p.path.slice(5);
    for (const s of (p.data?.sessions || []) as Session[]) {
      const ev = toEvent(date, s, s.workoutId ? workouts[s.workoutId] : undefined, profile);
      if (ev) events.push(ev);
      else if (s.done && doneIds) doneIds.add(`mltri-${date}-${s.id}`); // erledigt: in intervals.icu stehen lassen
    }
  }
  return events;
}

type Icu = (path: string, init?: RequestInit) => Promise<any>;

// Aktivitäten (Garmin → intervals.icu) ins Tagebuch: mit der Plan-Einheit verknüpfen, Einheit abhaken.
// Selbst eingetragene Tagebuch-Einträge werden nie überschrieben.
const lapsOf = async (icu: Icu, a: Activity, sport: string) => {
  try {
    const r = await icu(`https://intervals.icu/api/v1/activity/${a.id}/intervals`);
    return toLaps(r?.icu_intervals, sport);
  } catch (_) { return []; } // Runden sind nett, aber kein Grund für einen Fehler
};

async function importActivities(sb: SupabaseClient, uid: string, icu: Icu, from: string, done: Record<string, string>, relaps = false) {
  const imported: string[] = [];
  const back = addDays(from, -3);
  const acts = ((await icu(`/activities?oldest=${back}&newest=${from}`)) || []) as Activity[];
  if (relaps) {
    // Runden für schon eingetragene Aktivitäten nachtragen (auch in selbst angelegten Einträgen nur das Feld laps)
    for (const a of acts) {
      const sport = sportOf(a);
      if (!a?.id || !sport) continue;
      const { data: rows } = await sb.from("docs").select("path,data").eq("user_id", uid).eq("deleted", false)
        .like("path", "log/%").eq("data->>activityId", a.id).limit(1);
      const row = rows && rows[0];
      if (!row) continue;
      const laps = await lapsOf(icu, a, sport);
      if (!laps.length) continue;
      const { error } = await sb.from("docs").upsert({ user_id: uid, path: row.path, data: { ...row.data, laps }, deleted: false },
        { onConflict: "user_id,path" });
      if (error) throw error;
      imported.push(row.path.slice(4) + " (Runden)");
    }
    return imported;
  }
  const todoActs = acts.filter((a) => a?.id && sportOf(a) && !done[a.id]);
  if (todoActs.length) {
    const evs = ((await icu(`/events?oldest=${back}&newest=${from}&category=WORKOUT`)) || []) as
      { id: number; external_id?: string }[];
    const evMap = new Map(evs.map((e) => [e.id, e.external_id || ""]));
    for (const a of todoActs) {
      const sport = sportOf(a), date = (a.start_date_local || "").slice(0, 10);
      const { data: pd } = await sb.from("docs").select("data").eq("user_id", uid).eq("path", `plan/${date}`).maybeSingle();
      const plan = pd?.data && Array.isArray(pd.data.sessions) ? pd.data : null;
      let sid = "";
      const ext = a.paired_event_id ? evMap.get(a.paired_event_id) || "" : "";
      if (ext.startsWith(`mltri-${date}-`)) sid = ext.slice(`mltri-${date}-`.length);
      if (!sid && plan) {
        const c = (plan.sessions as Session[]).filter((x) => x.sport === sport && !x.done);
        if (c.length === 1) sid = c[0].id;
      }
      const sess = plan && sid ? (plan.sessions as Session[]).find((x) => x.id === sid) : undefined;
      if (!sess) sid = "";
      if (!sid) {
        // Ohne passende Plan-Einheit nicht doppelt eintragen, wenn es für den Tag schon einen Eintrag dieser Sportart gibt
        const { data: same } = await sb.from("docs").select("path").eq("user_id", uid).eq("deleted", false)
          .like("path", "log/%").eq("data->>date", date).eq("data->>sport", sport).limit(1);
        if (same && same.length) { done[a.id] = date; continue; }
      }
      const entry: Record<string, unknown> = toLog(a, sport, sid, sess?.title || "");
      const laps = await lapsOf(icu, a, sport);
      if (laps.length) entry.laps = laps;
      const { data: ex } = await sb.from("docs").select("data,deleted").eq("user_id", uid).eq("path", `log/${entry.id}`).maybeSingle();
      if (!ex || ex.deleted || !ex.data || ex.data.src === "intervals") {
        const { error } = await sb.from("docs").upsert({ user_id: uid, path: `log/${entry.id}`, data: entry, deleted: false },
          { onConflict: "user_id,path" });
        if (error) throw error;
        imported.push(entry.id as string);
      }
      if (sess && !sess.done) {
        sess.done = true;
        const { error } = await sb.from("docs").upsert({ user_id: uid, path: `plan/${date}`, data: plan, deleted: false },
          { onConflict: "user_id,path" });
        if (error) throw error;
      }
      done[a.id] = date;
    }
  }
  for (const id of Object.keys(done)) if (done[id] < addDays(from, -10)) delete done[id];
  return imported;
}

// Gesundheitsdaten von intervals.icu (kommen dort von Garmin) als health/<datum> ablegen.
// Alle einfachen Werte werden übernommen; nur geänderte Tage werden geschrieben.
async function importWellness(sb: SupabaseClient, uid: string, icu: Icu, oldest: string, newest: string) {
  const rows = ((await icu(`/wellness?oldest=${oldest}&newest=${newest}`)) || []) as Record<string, unknown>[];
  const { data: have } = await sb.from("docs").select("path,data").eq("user_id", uid)
    .gte("path", `health/${oldest}`).lte("path", `health/${newest}`);
  const old = new Map((have || []).map((r) => [r.path, JSON.stringify(r.data)]));
  const up: { user_id: string; path: string; data: Record<string, unknown>; deleted: boolean }[] = [];
  for (const w of rows) {
    const date = String(w.id || "");
    if (!/^\d{4}-\d\d-\d\d$/.test(date)) continue;
    const d: Record<string, unknown> = { date, src: "intervals" };
    for (const [k, v] of Object.entries(w)) {
      if (k === "id" || k === "updated" || v === null || v === "" || typeof v === "object") continue;
      d[k] = v;
    }
    if (Object.keys(d).length <= 2) continue; // leerer Tag
    const path = `health/${date}`;
    if (old.get(path) === JSON.stringify(d)) continue;
    up.push({ user_id: uid, path, data: d, deleted: false });
  }
  for (let i = 0; i < up.length; i += 500) {
    const { error } = await sb.from("docs").upsert(up.slice(i, i + 500), { onConflict: "user_id,path" });
    if (error) throw error;
  }
  return up.length;
}

// Abgleich für einen Nutzer mit seinem Schlüssel
async function syncUser(sb: SupabaseClient, uid: string, key: string, o: Opts) {
  const auth = "Basic " + btoa("API_KEY:" + key);
  const icu = async (path: string, init: RequestInit = {}) => {
    const r = await fetch(path.startsWith("http") ? path : API + path, {
      ...init,
      headers: { Authorization: auth, "Content-Type": "application/json", ...(init.headers || {}) },
    });
    const t = await r.text();
    if (!r.ok) throw new Error(`intervals.icu ${r.status}: ${t.slice(0, 300)}`);
    return t ? JSON.parse(t) : null;
  };

  const from = day(new Date());
  const to = addDays(from, o.days - 1);
  const { data: st } = await sb.from("docs").select("data").eq("user_id", uid).eq("path", STATE).maybeSingle();
  const sent: Record<string, string> = (st?.data?.sent as Record<string, string>) || {};
  const done: Record<string, string> = (st?.data?.imported as Record<string, string>) || {};
  let wellnessFull = (st?.data?.wellnessFull as string) || "";
  const saveState = (extra: Record<string, unknown>) =>
    sb.from("docs").upsert(
      { user_id: uid, path: STATE, data: { sent, imported: done, wellnessFull, last: new Date().toISOString(), from, to, ...extra }, deleted: false },
      { onConflict: "user_id,path" },
    );

  try {
    const doneIds = new Set<string>();
    const events = await buildEvents(sb, uid, from, to, doneIds);

    // 1. Neue oder geänderte Einheiten senden
    const todo: IcuEvent[] = [];
    const hashes: Record<string, string> = {};
    for (const ev of events) {
      if (o.only && ev.external_id !== o.only) continue;
      hashes[ev.external_id] = await hash(JSON.stringify(ev));
      if (o.force || o.only || sent[ev.external_id] !== hashes[ev.external_id]) todo.push(ev);
    }
    if (o.only && !todo.length) throw new Error(`Einheit ${o.only} nicht im Zeitraum ${from} bis ${to}`);
    if (todo.length) await icu("/events/bulk?upsert=true", { method: "POST", body: JSON.stringify(todo) });
    for (const ev of todo) sent[ev.external_id] = hashes[ev.external_id];

    // 2. Einheiten löschen, die aus dem Plan verschwunden sind (nur unsere, nur ab heute)
    const removed: string[] = [];
    if (!o.only) {
      const keep = new Set([...events.map((e) => e.external_id), ...doneIds]);
      const list = (await icu(`/events?oldest=${from}&newest=${to}&category=WORKOUT`)) as
        { id: number; external_id?: string }[];
      for (const e of list || []) {
        if (e.external_id?.startsWith("mltri-") && !keep.has(e.external_id)) {
          await icu(`/events/${e.id}`, { method: "DELETE" });
          removed.push(e.external_id);
          delete sent[e.external_id];
        }
      }
      for (const id of Object.keys(sent)) if (id.slice(6, 16) < from) delete sent[id];
    }

    // 3. Fertige Aktivitäten der letzten Tage ins Tagebuch holen
    const imported = o.only ? [] : await importActivities(sb, uid, icu, from, done, o.laps);
    // Gesundheitsdaten: ein Fehler hier soll den Plan-Abgleich nicht stören
    // Einmal am Tag das letzte Jahr nachziehen (für Historie, die intervals.icu später von Garmin holt), sonst 7 Tage.
    const fullDone = st?.data?.wellnessFull === from;
    const health = o.only ? 0 : await importWellness(sb, uid, icu, o.wellnessFrom || addDays(from, fullDone ? -7 : -400), from)
      .then((n) => { if (!fullDone) wellnessFull = from; return n; })
      .catch((e) => "Fehler: " + String((e as Error).message || e).slice(0, 200));

    if (o.inspect) {
      const list = (await icu(`/events?oldest=${from}&newest=${to}&category=WORKOUT`)) as any[];
      const view = (list || []).filter((e) => e.external_id?.startsWith("mltri-")).map((e) => ({
        external_id: e.external_id, name: e.name, type: e.type, moving_time: e.moving_time, distance: e.distance,
        steps: e.workout_doc?.steps,
      }));
      const acts = ((await icu(`/activities?oldest=${addDays(from, -1)}&newest=${from}`)) || []) as Record<string, unknown>[];
      const actView = acts.slice(0, 5).map((a) => Object.fromEntries(Object.entries(a).filter(([k, v]) =>
        v !== null && typeof v !== "object" && /^(id|type|name|start_date_local|distance|moving_time|elapsed_time|average_heartrate|max_heartrate|icu_average_watts|icu_weighted_avg_watts|calories|icu_training_load|paired_event_id|source|average_cadence)$/.test(k))));
      let ivSample: unknown = null;
      if (acts.length) {
        try {
          const r = await icu(`https://intervals.icu/api/v1/activity/${acts[0].id}/intervals`);
          ivSample = { keys: Object.keys(r || {}), n: r?.icu_intervals?.length, first: (r?.icu_intervals || []).slice(0, 3) };
        } catch (e) { ivSample = String((e as Error).message || e).slice(0, 300); }
      }
      await sb.from("docs").upsert({ user_id: uid, path: "sync/inspect", data: { at: new Date().toISOString(), view, acts: actView, ivSample }, deleted: false },
        { onConflict: "user_id,path" });
    }

    await saveState({ error: null });
    return { ok: true, sent: todo.length, removed: removed.length, imported, health, unchanged: events.length - todo.length };
  } catch (e) {
    const msg = String((e as Error).message || e);
    // Fehler beim Nutzer ablegen, damit die App ihn anzeigen kann (z. B. falscher Schlüssel)
    await saveState({ error: /intervals\.icu 40[13]/.test(msg) ? "Schlüssel wird von intervals.icu abgelehnt" : msg.slice(0, 200) });
    return { ok: false, error: msg.slice(0, 200) };
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const url = new URL(req.url);
  const o: Opts = {
    dry: url.searchParams.get("dry") === "1",
    only: url.searchParams.get("only") || "",
    force: url.searchParams.get("force") === "1",
    inspect: url.searchParams.get("inspect") === "1",
    days: Math.min(Math.max(parseInt(url.searchParams.get("days") || "14") || 14, 1), 42),
    laps: url.searchParams.get("laps") === "1",
    wellnessFrom: /^\d{4}-\d\d-\d\d$/.test(url.searchParams.get("wellness_from") || "") ? url.searchParams.get("wellness_from")! : "",
  };
  let onlyUser = url.searchParams.get("user") || "";

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  try {
    // Wer darf aufrufen? Der Zeitplan (pg_cron) mit dem internen Secret darf alle abgleichen.
    // Alle anderen nur mit Login und nur sich selbst; force/inspect/wellness_from nur über den Zeitplan.
    const { data: sec } = await sb.from("app_secrets").select("value").eq("name", "notify_secret").maybeSingle();
    const internal = !!sec?.value && req.headers.get("x-cron-secret") === sec.value;
    if (!internal) {
      const jwt = (req.headers.get("authorization") || "").replace(/^Bearer /, "");
      const { data } = jwt ? await sb.auth.getUser(jwt) : { data: null };
      if (!data?.user) return json({ ok: false, error: "Nur mit Login" }, 401);
      onlyUser = data.user.id;
      o.force = false; o.inspect = false; o.wellnessFrom = "";
    }

    // dry=1 zeigt Plandaten, nur die eigenen.
    if (o.dry) {
      if (internal) return json({ ok: false, error: "dry=1 nur mit Login" }, 400);
      const from = day(new Date());
      const to = addDays(from, o.days - 1);
      return json({ ok: true, from, to, events: await buildEvents(sb, onlyUser, from, to) });
    }

    // Wer wird abgeglichen? Alle mit eigenem Schlüssel, dazu Coaches ohne eigenen Schlüssel mit dem Secret.
    const keys = new Map<string, string>();
    const { data: integ, error: e1 } = await sb.from("integrations").select("user_id,intervals_key").not("intervals_key", "is", null);
    if (e1) throw e1;
    for (const r of integ || []) keys.set(r.user_id, r.intervals_key);
    const fallback = Deno.env.get("INTERVALS_API_KEY");
    if (fallback) {
      const { data: co, error: e2 } = await sb.from("coaches").select("user_id");
      if (e2) throw e2;
      for (const r of co || []) if (!keys.has(r.user_id)) keys.set(r.user_id, fallback);
    }
    if (onlyUser && !keys.has(onlyUser)) return json({ ok: false, error: "Kein intervals.icu-Schlüssel hinterlegt" }, 404);
    if (o.only && !onlyUser && keys.size > 1) return json({ ok: false, error: "only= braucht user=" }, 400);

    const results: Record<string, unknown> = {};
    for (const [uid, key] of keys) {
      if (onlyUser && uid !== onlyUser) continue;
      results[uid.slice(0, 8)] = await syncUser(sb, uid, key, o);
    }
    return json({ ok: true, users: Object.keys(results).length, results });
  } catch (e) {
    console.error(e);
    return json({ ok: false, error: "Abgleich fehlgeschlagen" }, 500);
  }
});
