// Zumi — приём SMS для подтверждения номера (миграция 048).
// Человек нажимает в Zumi «Confirm by SMS» и отправляет на номер Zumi «Zumi code 123456».
// Android-телефон Zumi с приложением-пересыльщиком (например, «SMS to URL Forwarder») пересылает
// каждое входящее SMS сюда → confirm_sms_code() подтверждает номер, С КОТОРОГО пришло SMS.
//
// Секрет (Supabase → Edge Functions → Secrets):
//   SMS_WEBHOOK_SECRET — длинная случайная строка. Та же строка — в приложении на телефоне:
//   заголовок  x-sms-secret: <строка>   (или, если приложение не умеет заголовки, ?key=<строка> в адресе)
// SUPABASE_URL и SUPABASE_SERVICE_ROLE_KEY Supabase подставляет сам.
// Настройка функции: «Verify JWT» — ВЫКЛЮЧЕНО (телефон не знает ключей Supabase).
//
// Понимает разные приложения: {"from","text"} (SMS to URL Forwarder), {"sender","message"},
// {"phoneNumber","message"} и {"payload":{"phoneNumber","message"}} (SMS Gateway for Android).

import { createClient } from "jsr:@supabase/supabase-js@2";

const SECRET = (Deno.env.get("SMS_WEBHOOK_SECRET") ?? "").trim();
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

function sameText(a: string, b: string): boolean {
  if (!a || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

const pick = (o: Record<string, unknown> | undefined, keys: string[]) => {
  for (const k of keys) {
    const v = o?.[k];
    if (typeof v === "string" && v.trim()) return v.trim();
    if (typeof v === "number") return String(v);
  }
  return "";
};

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("ok");
  const url = new URL(req.url);
  const given = (req.headers.get("x-sms-secret") ?? url.searchParams.get("key") ?? "").trim();
  if (!SECRET || !sameText(given, SECRET)) return new Response("forbidden", { status: 403 });

  let body: Record<string, unknown> = {};
  try {
    const raw = await req.text();
    try {
      body = JSON.parse(raw);
    } catch {
      body = Object.fromEntries(new URLSearchParams(raw)); // на случай формы вместо JSON
    }
  } catch { /* пустое тело */ }
  const inner = (typeof body.payload === "object" && body.payload) ? body.payload as Record<string, unknown> : body;
  const from = pick(inner, ["from", "sender", "phoneNumber", "phone", "number", "msisdn"]);
  const text = pick(inner, ["text", "message", "body", "content", "msg"]);
  if (!from || !text) return new Response("ignored");

  const { data, error } = await db.rpc("confirm_sms_code", { p_text: text, p_from: from });
  if (error) {
    console.error("confirm_sms_code failed", error.message);
    return new Response("error", { status: 500 });
  }
  // текст SMS и номер в журнал не пишем
  console.log("sms-webhook", data);
  return new Response(String(data ?? "ok"));
});
