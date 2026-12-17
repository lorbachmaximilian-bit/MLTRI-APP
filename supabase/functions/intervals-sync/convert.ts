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
// Ziffern im Hinweis würde intervals.icu als Dauer/Ziel lesen, daher nur ziffernfreie Hinweise als Ansage.
const cue = (st: Step) => {
  const n = (st.note || "").replace(/[\r\n\-\[\]<>^]/g, " ").replace(/\s+/g, " ").trim();
  if (n && !/\d/.test(n) && n.length <= 40) return n;
  return LABEL[st.type || ""] || "Intervall";
};

function target(sport: string, st: Step, p: Profile): string {
  if (sport === "bike" && st.lo) {
    const lo = Math.round(st.lo), hi = Math.round(st.hi || st.lo);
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

function stepLines(sport: string, st: Step, p: Profile): string[] {
  const len = st.dist ? `${Math.round(st.dist)}mtr` : st.dur ? dur(st.dur) : "";
  if (!len) return [];
  const out = [`- ${cue(st)} ${len} ${target(sport, st, p)}`.trimEnd()];
  if (sport === "swim" && st.rest) out.push(`- Pause ${dur(st.rest)}`);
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
      if (lines.length) blocks.push(`${st.count || 1}x\n${lines.join("\n")}`);
    } else {
      const lines = stepLines(sport, st, p);
      if (lines.length) blocks.push(lines.join("\n"));
    }
  }
  return blocks.join("\n\n");
}

function notes(w?: Workout): string[] {
  const out: string[] = [];
  const walk = (steps: Step[]) => {
    for (const st of steps) {
      if (st.kind === "repeat") walk(st.steps || []);
      else if (st.note && /\d/.test(st.note) && !out.includes(st.note)) out.push(st.note);
    }
  };
  walk(w?.steps || []);
  return out;
}

export function toEvent(date: string, s: Session, w: Workout | undefined, p: Profile): IcuEvent | null {
  const sport = s.sport || w?.sport || "";
  const type = TYPES[sport];
  if (!type || s.done) return null;
  const time = /^\d{1,2}:\d{2}$/.test(s.time || "") ? s.time!.padStart(5, "0") : "06:00";
  const text = w && w.sport === sport ? workoutText(w, p) : "";
  const head = [s.desc, w?.where?.why].filter(Boolean).join("\n\n");
  const extra = notes(w).map((n) => `• ${n}`).join("\n");
  const ex = (w?.exercises || []).map((e) =>
    `• ${e.name || "Übung"}: ${e.sets || ""}×${e.reps || ""}${e.load ? " @ " + e.load : ""}${e.note ? " (" + e.note + ")" : ""}`
  ).join("\n");
  // Freitext darf keine Zeilen mit "-" am Anfang haben, sonst liest intervals.icu sie als Schritte.
  const safe = (t: string) => t.split("\n").map((l) => l.replace(/^\s*-\s*/, "• ")).join("\n");
  const description = [safe(head), ex && "Übungen:\n" + safe(ex), extra && "Hinweise:\n" + safe(extra), text].filter(Boolean).join("\n\n");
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
