// Holt fertige Aktivitäten (Garmin → intervals.icu) und trägt sie ins Tagebuch der App ein (log/...).
// Verknüpfung mit der Plan-Einheit: zuerst über das von intervals.icu gepaarte geplante Workout
// (unsere external_id mltri-<datum>-<sessionId>), sonst gleicher Tag + gleiche Sportart.

export type Activity = {
  id: string; start_date_local?: string; type?: string; name?: string;
  distance?: number; moving_time?: number; elapsed_time?: number;
  average_heartrate?: number; max_heartrate?: number;
  icu_average_watts?: number; icu_weighted_avg_watts?: number; average_watts?: number;
  calories?: number; icu_training_load?: number; paired_event_id?: number;
  average_cadence?: number; icu_rpe?: number;
};

const SPORT: Record<string, string> = {
  Swim: "swim", OpenWaterSwim: "swim",
  Ride: "bike", VirtualRide: "bike", GravelRide: "bike", MountainBikeRide: "bike", EBikeRide: "bike",
  Run: "run", VirtualRun: "run", TrailRun: "run",
  WeightTraining: "strength",
};
export const sportOf = (a: Activity) => SPORT[a.type || ""] || "";

const mmss = (s: number) => {
  s = Math.round(s);
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
};
const hms = (s: number) => {
  s = Math.round(s);
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}` : `${m}:${String(r).padStart(2, "0")}`;
};
const de = (n: number, d = 0) => n.toLocaleString("de-DE", { maximumFractionDigits: d, minimumFractionDigits: d });
const r = (n?: number) => (n ? Math.round(n) : "");

export function toLog(a: Activity, sport: string, sessionId: string, title: string) {
  const date = (a.start_date_local || "").slice(0, 10);
  const mov = a.moving_time || 0, ela = a.elapsed_time || mov;
  const dist = a.distance || 0;
  let pace = "";
  if (dist > 0 && mov > 0) {
    if (sport === "swim") pace = mmss(mov / (dist / 100));
    if (sport === "run") pace = mmss(mov / (dist / 1000));
  }
  const parts: string[] = [];
  if (dist) parts.push(sport === "swim" ? `${de(dist)} m` : `${de(dist / 1000, 2)} km`);
  if (mov) parts.push(`in Bewegung ${hms(mov)}`);
  if (ela && ela - mov > 60) parts.push(`gesamt ${hms(ela)}`);
  if (a.max_heartrate) parts.push(`max HF ${Math.round(a.max_heartrate)}`);
  if (a.average_cadence && sport !== "swim") parts.push(`Ø Kadenz ${Math.round(a.average_cadence * (sport === "run" ? 2 : 1))}`);
  if (a.icu_training_load) parts.push(`Belastung (TSS) ${Math.round(a.icu_training_load)}`);
  const w = a.icu_average_watts || a.average_watts;
  return {
    id: sessionId ? "l" + sessionId : "li" + a.id,
    date, sport, title: title || a.name || "Training",
    dur: Math.round((sport === "swim" ? ela : mov) / 60),
    kcal: r(a.calories), hr: a.average_heartrate ? String(Math.round(a.average_heartrate)) : "",
    avgW: sport === "bike" && w ? String(Math.round(w)) : "",
    np: sport === "bike" && a.icu_weighted_avg_watts ? String(Math.round(a.icu_weighted_avg_watts)) : "",
    pace, rpe: a.icu_rpe ? String(a.icu_rpe) : "", hrv: "", sleep: "",
    note: `Von Garmin: ${parts.join(", ")}.`,
    sessionId, src: "intervals", activityId: a.id,
  };
}

// Runden/Intervalle aus intervals.icu (GET /activity/{id}/intervals → icu_intervals), kompakt fürs Tagebuch.
// t = Zeit in s, dist in m, pace als Text (Schwimmen /100 m, Laufen /km), w = Ø Watt, hr/hrMax = Puls.
export type Lap = { n: number; type: string; label?: string; t: number; dist?: number; pace?: string; w?: number; hr?: number; hrMax?: number; cad?: number };
export function toLaps(raw: Record<string, any>[] | undefined, sport: string): Lap[] {
  const out: Lap[] = [];
  for (const r of raw || []) {
    const t = Math.round(r.moving_time || r.elapsed_time || 0);
    const dist = r.distance ? Math.round(r.distance) : 0;
    if (!t && !dist) continue;
    let pace = "";
    if (dist > 0 && t > 0) {
      if (sport === "swim") pace = mmss(t / (dist / 100));
      if (sport === "run") pace = mmss(t / (dist / 1000));
    }
    const lap: Lap = { n: out.length + 1, type: r.type === "RECOVERY" ? "rest" : "work", t };
    if (r.label) lap.label = String(r.label).slice(0, 40);
    if (dist) lap.dist = dist;
    if (pace) lap.pace = pace;
    if (r.average_watts && sport === "bike") lap.w = Math.round(r.average_watts);
    if (r.average_heartrate) lap.hr = Math.round(r.average_heartrate);
    if (r.max_heartrate) lap.hrMax = Math.round(r.max_heartrate);
    if (r.average_cadence && sport !== "swim") lap.cad = Math.round(r.average_cadence * (sport === "run" ? 2 : 1));
    out.push(lap);
    if (out.length >= 200) break;
  }
  return out;
}
