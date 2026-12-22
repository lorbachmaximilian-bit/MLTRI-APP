// coaching-signup: Anmeldung zum Coaching aus der App (coaching.html), ohne Einladungscode.
// GET  → Aktion (Gratis-Monat) + freie Plätze
// POST { name, email, password, phone, package, months, fueling_addon, extras[], goal, race_date, level, hours,
//        devices, message, accept_terms, accept_privacy, early_start, website(=Honigtopf) }
// Legt ein sofort bestätigtes Konto an, verknüpft es mit dem Coach (coach_clients) und speichert die Anmeldung.
// Der Vertrag kommt erst nach dem kostenlosen Erstgespräch mit Bestätigung des Coaches zustande.
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, "Content-Type": "application/json" } });

// Preise wie auf mltricoaching.de (Stand 17.12.2026). Endpreise, keine USt. (§ 19 UStG).
const ONLINE: Record<number, number> = { 3: 99, 6: 89, 12: 79 };
function priceNote(pkg: string, months: number | null, addon: boolean): string {
  if (pkg === "online" && months) return `Online-Coaching ${months} Monate: ${ONLINE[months]} €/Monat` + (addon ? " + Fueling-Add-on 29 €/Monat" : "");
  if (pkg === "fueling" && months) return `Fueling-Coaching pur ${months} Monate: 49–59 €/Monat (genau im Erstgespräch)`;
  if (pkg === "race") return "Renntag-Fueling-Paket: 179–229 € einmalig (genau im Erstgespräch)";
  if (pkg === "offen") return "Paket noch offen, klären wir im Erstgespräch";
  return "";
}
const clip = (v: unknown, n: number) => String(v ?? "").trim().slice(0, n);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  if (req.method === "GET") {
    const { data, error } = await sb.rpc("coaching_promo");
    if (error) return json({ ok: false, error: "Gerade nicht möglich." }, 500);
    return json({ ok: true, promo: data });
  }
  if (req.method !== "POST") return json({ ok: false, error: "Nur GET/POST" }, 405);

  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json({ ok: false, error: "Ungültige Anfrage" }, 400); }
  if (clip(b.website, 200)) return json({ ok: true, promo: false, account: false }); // Bot: still verwerfen

  // Bremse gegen massenhafte Anmeldungen (legt sonst beliebig viele bestätigte Konten an)
  const since = new Date(Date.now() - 3600_000).toISOString();
  const { count: recent } = await sb.from("coaching_signups").select("id", { count: "exact", head: true }).gte("created_at", since);
  if ((recent ?? 0) >= 20) return json({ ok: false, error: "Gerade sehr viele Anmeldungen. Bitte in einer Stunde nochmal versuchen." }, 429);

  const name = clip(b.name, 80);
  const email = clip(b.email, 200).toLowerCase();
  const password = String(b.password || "");
  const phone = clip(b.phone, 40);
  const pkg = String(b.package || "");
  const months = pkg === "race" || pkg === "offen" ? null : Number(b.months);
  const addon = pkg === "online" && b.fueling_addon === true;
  const extras = Array.isArray(b.extras) ? b.extras.map(String).filter((x) => ["vorort", "renntag"].includes(x)) : [];

  if (!name) return json({ ok: false, error: "Bitte deinen Namen eingeben." }, 400);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return json({ ok: false, error: "Bitte gültige E-Mail eingeben." }, 400);
  if (!["online", "fueling", "race", "offen"].includes(pkg)) return json({ ok: false, error: "Bitte ein Paket wählen." }, 400);
  if (pkg !== "race" && pkg !== "offen" && ![3, 6, 12].includes(months as number)) return json({ ok: false, error: "Bitte eine Laufzeit wählen." }, 400);
  if (b.accept_terms !== true || b.accept_privacy !== true) return json({ ok: false, error: "Bitte Bedingungen und Datenschutz bestätigen." }, 400);
  if (password && (password.length < 8 || password.length > 72)) return json({ ok: false, error: "Passwort braucht mindestens 8 Zeichen." }, 400);

  const { data: dup } = await sb.from("coaching_signups").select("id").eq("email", email).maybeSingle();
  if (dup) return json({ ok: false, error: "Mit dieser E-Mail gibt es schon eine Anmeldung. Ich melde mich bei dir." }, 409);

  // Konto anlegen (wenn Passwort angegeben). Gibt es die E-Mail schon, bleibt das Konto, wie es ist.
  let userId: string | null = null;
  let account: "new" | "exists" | false = false;
  if (password) {
    const { data: created, error } = await sb.auth.admin.createUser({
      email, password, email_confirm: true, user_metadata: { name },
    });
    if (created?.user) { userId = created.user.id; account = "new"; }
    else if (/already|registered|exists/i.test(error?.message || "")) account = "exists";
    else return json({ ok: false, error: "Konto konnte nicht angelegt werden. Bitte später nochmal." }, 500);
  }

  const { data: res, error: e2 } = await sb.rpc("coaching_signup_insert", {
    s: {
      user_id: userId, name, email, phone, package: pkg, months, fueling_addon: addon, extras,
      goal: clip(b.goal, 300), race_date: /^\d{4}-\d{2}-\d{2}$/.test(String(b.race_date || "")) ? b.race_date : "",
      level: clip(b.level, 60), hours: clip(b.hours, 40), devices: clip(b.devices, 200), message: clip(b.message, 1500),
      price_note: priceNote(pkg, months, addon), early_start: b.early_start === true,
      ref_code: clip(String(b.ref_code || "").replace(/[^A-Za-z0-9]/g, ""), 12),
    },
  });
  if (e2 || !res) {
    if (userId) await sb.auth.admin.deleteUser(userId); // nichts Halbes zurücklassen
    return json({ ok: false, error: "Anmeldung konnte nicht gespeichert werden. Bitte später nochmal." }, 500);
  }
  if (userId && res.coach_id) {
    await sb.from("coach_clients").insert({ coach_id: res.coach_id, client_id: userId, name });
  }
  return json({ ok: true, promo: res.promo === true, founding: res.founding === true, percent: res.percent, months: res.months, account });
});
