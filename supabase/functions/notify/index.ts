// notify: schickt eine Web-Push-Nachricht an alle Geräte eines Nutzers.
// Aufruf nur aus der Datenbank (notify_user → pg_net) mit Header x-notify-secret.
// POST { user, title, body, url }
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Nur POST", { status: 405 });
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { data: sec } = await sb.from("app_secrets").select("name,value").in("name", ["notify_secret", "vapid_public", "vapid_private"]);
  const S = Object.fromEntries((sec || []).map((r) => [r.name, r.value]));
  if (!S.notify_secret || req.headers.get("x-notify-secret") !== S.notify_secret) return new Response("no", { status: 403 });
  let b: { user?: string; title?: string; body?: string; url?: string };
  try { b = await req.json(); } catch { return new Response("bad", { status: 400 }); }
  if (!b.user) return new Response("bad", { status: 400 });

  webpush.setVapidDetails("mailto:kontakt@mltricoaching.de", S.vapid_public, S.vapid_private);
  const { data: subs } = await sb.from("push_subs").select("endpoint,p256dh,auth").eq("user_id", b.user);
  const payload = JSON.stringify({ title: String(b.title || "ML Tri Training").slice(0, 80), body: String(b.body || "").slice(0, 200), url: b.url || "./" });
  let sent = 0;
  for (const s of subs || []) {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400 });
      sent++;
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await sb.from("push_subs").delete().eq("endpoint", s.endpoint); // Gerät abgemeldet
    }
  }
  return new Response(JSON.stringify({ sent }), { headers: { "Content-Type": "application/json" } });
});
