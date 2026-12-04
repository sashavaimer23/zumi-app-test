// Zumi — письмо «Подтвердите почту» (миграция 051). Кнопка в профиле → это письмо → ссылка
// zumihome.com/?verify_email=<токен> → страница «Email confirmed».
// Как создать: Edge Functions → Deploy a new function → Via Editor → имя email-verify → вставить → Deploy.
// «Verify JWT» — ВЫКЛЮЧИТЬ (проверяем вход сами). Секреты — те же, что у email-notify (SMTP или Resend).

import { createClient } from "jsr:@supabase/supabase-js@2";
import { SMTPClient } from "https://deno.land/x/denomailer@1.6.0/mod.ts";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const db = createClient(URL_, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const SMTP_USER = (Deno.env.get("SMTP_USER") ?? "").trim();
const SMTP_PASS = (Deno.env.get("SMTP_PASS") ?? "").replace(/\s+/g, "");
const RESEND_KEY = (Deno.env.get("RESEND_API_KEY") ?? "").trim();
const FROM = (Deno.env.get("EMAIL_FROM") ?? "").trim() || `Zumi <${SMTP_USER}>`;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...cors, "Content-Type": "application/json" } });
const esc = (s: unknown) =>
  String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: u } = await db.auth.getUser(jwt);
  if (!u?.user) return json({ error: "auth" }, 401);

  const { data: t, error } = await db.rpc("email_check_new", { p_user: u.user.id });
  if (error) return json({ error: error.message.includes("TOO_MANY") ? "too_many" : "server" }, 400);
  const { data: s } = await db.from("app_settings").select("value").eq("key", "site_url").maybeSingle();
  const site = (s?.value as string) || "https://zumihome.com";
  const link = `${site}/?verify_email=${t.token}`;
  const subject = "Confirm your email for Zumi";
  const html = `<!doctype html><html><body style="margin:0;background:#F6F1EA;font-family:Arial,Helvetica,sans-serif;color:#1F2A26">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F6F1EA;padding:24px 12px"><tr><td align="center">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#ffffff;border-radius:18px;padding:28px">
<tr><td style="font-size:22px;font-weight:bold;color:#2F5248;letter-spacing:2px">ZUMI</td></tr>
<tr><td style="padding-top:18px;font-size:20px;font-weight:bold">Confirm your email</td></tr>
<tr><td style="padding-top:10px;font-size:15px;line-height:1.5">Hi ${esc(t.name)},<br><br>Tap the button to confirm
<b>${esc(t.email)}</b>. Then we can send you new messages and important updates about your listings.</td></tr>
<tr><td style="padding-top:22px"><a href="${link}" style="display:inline-block;background:#F07A5A;color:#ffffff;text-decoration:none;font-weight:bold;padding:13px 24px;border-radius:24px">Confirm my email</a></td></tr>
<tr><td style="padding-top:26px;font-size:12px;color:#7A857F;line-height:1.5">The link works for 3 days. If you did not ask for this, just ignore this email.</td></tr>
</table></td></tr></table></body></html>`;
  const text = `Hi ${t.name},\n\nConfirm your email for Zumi: ${link}\n\nThe link works for 3 days.`;
  try {
    if (RESEND_KEY) {
      const r = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { Authorization: `Bearer ${RESEND_KEY}`, "Content-Type": "application/json" },
        body: JSON.stringify({ from: FROM, to: [t.email], subject, html, text }),
      });
      if (!r.ok) throw new Error(`resend ${r.status}`);
    } else {
      const smtp = new SMTPClient({
        connection: { hostname: "smtp.gmail.com", port: 465, tls: true, auth: { username: SMTP_USER, password: SMTP_PASS } },
      });
      await smtp.send({ from: FROM, to: t.email, subject, content: text, html });
      await smtp.close();
    }
  } catch (e) {
    console.error("email-verify send failed", String(e));
    return json({ error: "send_failed" }, 500);
  }
  return json({ ok: true, email: t.email });
});
