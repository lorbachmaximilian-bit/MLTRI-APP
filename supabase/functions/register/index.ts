// register: neues Konto mit Einladungscode anlegen. Selbst-Registrierung in Supabase bleibt AUS,
// Konten entstehen nur hier – sofort bestätigt, ohne Bestätigungs-Mail.
// Wer sich mit dem Code eines Coaches registriert, wird dessen Kunde (coach_clients).
// POST { email, password, code, name }
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "Nur POST" }, 405);
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ ok: false, error: "Ungültige Anfrage" }, 400); }

  const email = String(body.email || "").trim().toLowerCase();
  const password = String(body.password || "");
  const code = String(body.code || "").trim().toUpperCase().replace(/\s+/g, "");
  const name = String(body.name || "").trim().slice(0, 60);

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 200) return json({ ok: false, error: "Bitte gültige E-Mail eingeben." }, 400);
  if (password.length < 8 || password.length > 72) return json({ ok: false, error: "Passwort braucht mindestens 8 Zeichen." }, 400);
  if (!name) return json({ ok: false, error: "Bitte deinen Namen eingeben." }, 400);
  if (!/^[A-Z0-9-]{4,20}$/.test(code)) return json({ ok: false, error: "Einladungscode stimmt nicht." }, 400);

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  const { data: inv, error: e1 } = await sb.from("invite_codes").select("code,coach_id,uses").eq("code", code).eq("active", true).maybeSingle();
  if (e1) return json({ ok: false, error: "Gerade nicht möglich, bitte später nochmal." }, 500);
  if (!inv) {
    await new Promise((r) => setTimeout(r, 800)); // Raten bremsen
    return json({ ok: false, error: "Einladungscode stimmt nicht." }, 403);
  }

  const { data: created, error: e2 } = await sb.auth.admin.createUser({
    email, password, email_confirm: true, user_metadata: { name },
  });
  if (e2 || !created?.user) {
    const taken = /already|registered|exists/i.test(e2?.message || "");
    return json({ ok: false, error: taken ? "Diese E-Mail hat schon ein Konto. Bitte anmelden." : "Konto konnte nicht angelegt werden." }, taken ? 409 : 500);
  }

  const uid = created.user.id;
  await sb.from("coach_clients").insert({ coach_id: inv.coach_id, client_id: uid, name });
  await sb.from("invite_codes").update({ uses: (inv.uses || 0) + 1 }).eq("code", code);
  return json({ ok: true });
});
