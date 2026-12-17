// intervals-sync: schickt die geplanten Einheiten der nächsten Tage an intervals.icu – für JEDEN Nutzer
// mit eigenem Schlüssel. intervals.icu gibt sie an Garmin Connect weiter, die Uhr holt sie sich von dort.
//
// Schlüssel: jeder Nutzer trägt seinen intervals.icu-Schlüssel in der App ein (Tabelle integrations,
// aus dem Browser nur schreibbar). Für Coaches (Tabelle coaches) ohne eigenen Eintrag gilt weiter das
// Secret INTERVALS_API_KEY.
// Aufruf: POST/GET .../functions/v1/intervals-sync
//   ?user=<uuid>  nur diesen Nutzer abgleichen
//   ?dry=1        nur anzeigen, nichts senden (nur mit Login, nur eigene Daten)
//   ?only=<id>    nur diese Einheit senden (external_id, z. B. mltri-2026-12-18-f111)
//   ?days=14      wie viele Tage ab heute
//   ?force=1      alles neu senden, auch wenn unverändert
//   ?inspect=1    Ergebnis von intervals.icu in docs sync/inspect ablegen
// Ohne Login: gleicht nur ab und gibt keine Plandaten preis.
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";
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

type Opts = { dry: boolean; only: string; force: boolean; inspect: boolean; days: number };

// Plan eines Nutzers als intervals.icu-Termine
async function buildEvents(sb: SupabaseClient, uid: string, from: string, to: string): Promise<IcuEvent[]> {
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
    }
  }
  return events;
}

// Abgleich für einen Nutzer mit seinem Schlüssel
async function syncUser(sb: SupabaseClient, uid: string, key: string, o: Opts) {
  const auth = "Basic " + btoa("API_KEY:" + key);
  const icu = async (path: string, init: RequestInit = {}) => {
    const r = await fetch(API + path, {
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
  const saveState = (extra: Record<string, unknown>) =>
    sb.from("docs").upsert(
      { user_id: uid, path: STATE, data: { sent, last: new Date().toISOString(), from, to, ...extra }, deleted: false },
      { onConflict: "user_id,path" },
    );

  try {
    const events = await buildEvents(sb, uid, from, to);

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
      const keep = new Set(events.map((e) => e.external_id));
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

    if (o.inspect) {
      const list = (await icu(`/events?oldest=${from}&newest=${to}&category=WORKOUT`)) as any[];
      const view = (list || []).filter((e) => e.external_id?.startsWith("mltri-")).map((e) => ({
        external_id: e.external_id, name: e.name, type: e.type, moving_time: e.moving_time, distance: e.distance,
        steps: e.workout_doc?.steps,
      }));
      await sb.from("docs").upsert({ user_id: uid, path: "sync/inspect", data: { at: new Date().toISOString(), view }, deleted: false },
        { onConflict: "user_id,path" });
    }

    await saveState({ error: null });
    return { ok: true, sent: todo.length, removed: removed.length, unchanged: events.length - todo.length };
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
  };
  let onlyUser = url.searchParams.get("user") || "";

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  try {
    // dry=1 zeigt Plandaten, daher nur mit Login und nur die eigenen.
    if (o.dry) {
      const jwt = (req.headers.get("authorization") || "").replace(/^Bearer /, "");
      const { data } = await sb.auth.getUser(jwt);
      if (!data?.user) return json({ ok: false, error: "dry=1 nur mit Login" }, 401);
      const from = day(new Date());
      const to = addDays(from, o.days - 1);
      return json({ ok: true, from, to, events: await buildEvents(sb, data.user.id, from, to) });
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
    if (onlyUser && !keys.has(onlyUser)) return json({ ok: false, error: "Nutzer hat keinen Schlüssel" }, 404);
    if (o.only && !onlyUser && keys.size > 1) return json({ ok: false, error: "only= braucht user=" }, 400);

    const results: Record<string, unknown> = {};
    for (const [uid, key] of keys) {
      if (onlyUser && uid !== onlyUser) continue;
      results[uid.slice(0, 8)] = await syncUser(sb, uid, key, o);
    }
    return json({ ok: true, users: Object.keys(results).length, results });
  } catch (e) {
    return json({ ok: false, error: String((e as Error).message || e) }, 500);
  }
});
