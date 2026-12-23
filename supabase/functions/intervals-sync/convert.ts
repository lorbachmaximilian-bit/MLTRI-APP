// Übersetzt Plan-Einheiten und Workouts der Tri-App in Termine für intervals.icu.
// Workout-Text im Format des intervals.icu Workout Builders:
//   https://forum.intervals.icu/t/workout-builder-syntax-quick-guide/123701

export type Profile = { ftp?: number; css?: string; runThr?: number };
export type Step = {
  kind: "step" | "repeat";
  type?: string; dur?: number; dist?: number; lo?: number; hi?: number;
  off?: number; rest?: number; note?: string;
  count?: number; steps?: Step[];
};
export type Exercise = { name?: string; sets?: number; reps?: string; load?: string; note?: string };
export type Workout = { id: string; name?: string; sport?: string; steps?: Step[]; exercises?: Exercise[]; durMin?: number; where?: { o?: string; why?: string } };
export type Session = { id: string; sport?: string; title?: string; time?: string; dur?: number; desc?: string; workoutId?: string; done?: boolean };
export type IcuEvent = {
  category: "WORKOUT"; start_date_local: string; type: string; name: string;
  description: string; external_id: string; moving_time?: number;
};

const TYPES: Record<string, string> = { bike: "Ride", run: "Run", swim: "Swim", strength: "WeightTraining" };
const LABEL: Record<string, string> = { warmup: "Einlaufen", cooldown: "Auslaufen", active: "Intervall", rest: "Pause", recovery: "Pause" };

const mmss = (s: number) => {
  s = Math.round(s);
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
};
const secs = (t?: string) => {
  const m = /^(\d+):(\d{2})$/.exec((t || "").trim());
  return m ? +m[1] * 60 + +m[2] : 0;
};
const dur = (s: number) => {
  s = Math.round(s);
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  return (h ? `${h}h` : "") + (m ? `${m}m` : "") + (r || (!h && !m) ? `${r}s` : "");
};
// Hinweis des Abschnitts als Ansage (erscheint auf der Uhr beim Schritt). Zeichen, die intervals.icu
// als Steuerzeichen liest, werden ersetzt.
const cue = (st: Step, sport: string) => {
  const n = (st.note || "").replace(/[\r\n\[\]<>^]/g, " ").replace(/^\s*-+\s*/, "").replace(/\s+/g, " ").trim();
  return safeUnits(n, sport) || LABEL[st.type || ""] || "Intervall";
};
// Zahl + Einheit (z. B. "20 min", "365 W", "50m") liest intervals.icu sonst als Dauer oder Ziel
// und verwirft dann den Hinweis. Darum Einheiten ausschreiben.
const UNITS: [RegExp, string][] = [
  [/^(min|m)$/i, "Min."], [/^(s|sek|sec)$/i, "Sek."], [/^h$/i, "Std."], [/^km$/i, "Kilometer"],
  [/^(mtr)$/i, "Meter"], [/^w$/i, "Watt"], [/^rpm$/i, "U/min"], [/^x$/i, "mal"],
];
function safeUnits(t: string, sport: string): string {
  return t
    .replace(/(\d)\s*(min|mtr|sek|sec|rpm|km|m|s|h|w|x)(?![a-zäöüß])/gi, (_, d, u) => {
      if (/^m$/i.test(u) && sport === "swim") return `${d} Meter`;
      for (const [re, word] of UNITS) if (re.test(u)) return `${d} ${word}`;
      return `${d} ${u}`;
    })
    .replace(/\b[zZ](\d)\b/g, "Zone $1") // "Z2" wäre sonst eine Zonen-Vorgabe
    .replace(/(\d)\s*%/g, "$1 Prozent")
    .replace(/(\d):(\d\d)/g, "$1.$2");
}

function target(sport: string, st: Step, p: Profile): string {
  if (sport === "bike" && st.lo) {
    const lo = Math.round(st.lo), hi = Math.round(st.hi || st.lo);
    // Aufwärmen/Ausfahren mit Bereich = Rampe (wie in der App und im Garmin/Zwift-Export): auf, bzw. ab
    if (lo !== hi && st.type === "warmup") return `ramp ${lo}-${hi}%`;
    if (lo !== hi && st.type === "cooldown") return `ramp ${hi}-${lo}%`;
    return lo === hi ? `${lo}%` : `${lo}-${hi}%`;
  }
  if (sport === "run" && st.lo) {
    // App speichert km/h. Langsames Tempo zuerst.
    const slow = mmss(3600 / st.lo), fast = mmss(3600 / (st.hi || st.lo));
    return slow === fast ? `${slow}/km Pace` : `${slow}/km-${fast}/km Pace`;
  }
  if (sport === "swim" && p.css && typeof st.off === "number") {
    const base = secs(p.css) + st.off;
    if (base > 0) return `${mmss(base)}/100m Pace`;
  }
  return "";
}

// Schritt-Art ausdrücklich setzen, sonst rät intervals.icu sie aus dem Ziel. Pausen beim Schwimmen
// als intensity=rest: Garmin zeigt sie dann als Erholung mit Countdown statt als Schwimmschritt.
const INTENSITY: Record<string, string> = { warmup: "warmup", cooldown: "cooldown", rest: "recovery", recovery: "recovery" };
const restLine = (s: number) => `- Pause ${dur(s)} intensity=rest`;

function stepLines(sport: string, st: Step, p: Profile): string[] {
  const len = st.dist ? `${Math.round(st.dist)}mtr` : st.dur ? dur(st.dur) : "";
  if (!len) return [];
  const isRest = st.type === "rest" || st.type === "recovery";
  const it = sport === "swim" && isRest ? "rest" : INTENSITY[st.type || ""];
  const out = [`- ${cue(st, sport)} ${len} ${target(sport, st, p)}${it ? " intensity=" + it : ""}`.replace(/\s+/g, " ").trimEnd()];
  if (sport === "swim" && st.rest) out.push(restLine(st.rest));
  return out;
}

// Verschachtelte Wiederholungen kann intervals.icu nicht: innere werden ausgeschrieben.
function flatten(steps: Step[]): Step[] {
  const out: Step[] = [];
  for (const st of steps) {
    if (st.kind === "repeat") for (let i = 0; i < (st.count || 1); i++) out.push(...flatten(st.steps || []));
    else out.push(st);
  }
  return out;
}

export function workoutText(w: Workout, p: Profile): string {
  const sport = w.sport || "";
  const blocks: string[] = [];
  for (const st of w.steps || []) {
    if (st.kind === "repeat") {
      const lines = flatten(st.steps || []).flatMap((s) => stepLines(sport, s, p));
      if (!lines.length) continue;
      // Garmin überspringt die letzte Pause einer Wiederholung. Beim Schwimmen darum die letzte
      // Runde ausschreiben: (N-1)x Block, dann die letzte Runde einzeln mit ihrer Pause.
      const n = st.count || 1;
      if (sport === "swim" && n > 1 && lines[lines.length - 1].includes("intensity=rest")) {
        blocks.push(`${n - 1 > 1 ? `${n - 1}x\n` : ""}${lines.join("\n")}`, lines.join("\n"));
      } else blocks.push(`${n}x\n${lines.join("\n")}`);
    } else {
      const lines = stepLines(sport, st, p);
      if (lines.length) blocks.push(lines.join("\n"));
    }
  }
  return blocks.join("\n\n");
}

export function toEvent(date: string, s: Session, w: Workout | undefined, p: Profile): IcuEvent | null {
  const sport = s.sport || w?.sport || "";
  const type = TYPES[sport];
  if (!type || s.done) return null;
  const time = /^\d{1,2}:\d{2}$/.test(s.time || "") ? s.time!.padStart(5, "0") : "06:00";
  const text = w && w.sport === sport ? workoutText(w, p) : "";
  const head = [s.desc, w?.where?.why].filter(Boolean).join("\n\n");
  const ex = (w?.exercises || []).map((e) =>
    `• ${e.name || "Übung"}: ${e.sets || ""}×${e.reps || ""}${e.load ? " @ " + e.load : ""}${e.note ? " (" + e.note + ")" : ""}`
  ).join("\n");
  // Freitext darf keine Zeilen mit "-" am Anfang haben, sonst liest intervals.icu sie als Schritte.
  const safe = (t: string) => t.split("\n").map((l) => l.replace(/^\s*-\s*/, "• ")).join("\n");
  const description = [safe(head), ex && "Übungen:\n" + safe(ex), text].filter(Boolean).join("\n\n");
  return {
    category: "WORKOUT",
    start_date_local: `${date}T${time}:00`,
    type,
    name: s.title || w?.name || "Training",
    description,
    external_id: `mltri-${date}-${s.id}`,
    ...(text ? {} : s.dur || w?.durMin ? { moving_time: (s.dur || w!.durMin!) * 60 } : {}),
  };
}
