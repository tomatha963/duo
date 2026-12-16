// Envoie une notification push aux appareils du foyer.
// Corps : { text: string, to?: "partner" | "all" | "me" }
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: { user } } = await sb.auth.getUser(jwt);
  if (!user) return json({ error: "auth" }, 401);

  let body: { text?: string; to?: string } = {};
  try { body = await req.json(); } catch { /* vide */ }
  const text = String(body.text || "").slice(0, 240);
  if (!text) return json({ error: "text" }, 400);

  const { data: me } = await sb.from("household_members").select("household_id").eq("user_id", user.id).maybeSingle();
  if (!me) return json({ sent: 0 });
  const { data: members } = await sb.from("household_members").select("user_id").eq("household_id", me.household_id);
  const targets = (members || []).map((m) => m.user_id).filter((u) => body.to === "all" || (body.to === "me" ? u === user.id : u !== user.id));
  if (!targets.length) return json({ sent: 0 });

  const { data: subs } = await sb.from("push_subs").select("endpoint, sub").in("user_id", targets);
  webpush.setVapidDetails(
    Deno.env.get("VAPID_SUBJECT") || "https://example.com",
    Deno.env.get("VAPID_PUBLIC_KEY")!,
    Deno.env.get("VAPID_PRIVATE_KEY")!,
  );
  const payload = JSON.stringify({ title: "Duo", body: text, url: "./#alertes" });
  let sent = 0;
  await Promise.all((subs || []).map(async (s) => {
    try { await webpush.sendNotification(s.sub, payload, { TTL: 86400 }); sent++; }
    catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await sb.from("push_subs").delete().eq("endpoint", s.endpoint);
    }
  }));
  return json({ sent });
});
