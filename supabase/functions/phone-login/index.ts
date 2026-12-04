// Zumi — вход без пароля по номеру телефона (миграция 050).
// Сайт: «Sign in with WhatsApp» → человек отправляет код со своего номера → сервер нашёл аккаунт,
// где этот номер подтверждён → сайт присылает сюда {code, secret} → мы одноразово получаем почту
// аккаунта (phone_login_take) и выдаём одноразовый вход (magic link token) → сайт входит.
// Пароли и почта человеку не нужны. Секрет знает только тот браузер, который начал вход.
//
// Как создать: Supabase → Edge Functions → Deploy a new function → Via Editor → имя phone-login,
// вставить этот код, Deploy. «Verify JWT» — ВЫКЛЮЧИТЬ (человек ещё не вошёл).
// Новых секретов не нужно: SUPABASE_URL и SUPABASE_SERVICE_ROLE_KEY Supabase подставляет сам.

import { createClient } from "jsr:@supabase/supabase-js@2";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  let code = "", secret = "";
  try {
    const b = await req.json();
    code = String(b?.code ?? "").trim();
    secret = String(b?.secret ?? "").trim();
  } catch { /* пусто */ }
  if (!/^\d{6}$/.test(code) || secret.length < 32) return json({ error: "bad_request" }, 400);

  const { data: email, error } = await db.rpc("phone_login_take", { p_code: code, p_secret: secret });
  if (error) {
    console.error("phone_login_take failed", error.message);
    return json({ error: "server" }, 500);
  }
  if (!email) return json({ error: "expired" }, 410);

  const { data, error: e2 } = await db.auth.admin.generateLink({ type: "magiclink", email: String(email) });
  const tokenHash = data?.properties?.hashed_token;
  if (e2 || !tokenHash) {
    console.error("generateLink failed", e2?.message);
    return json({ error: "server" }, 500);
  }
  return json({ token_hash: tokenHash });
});
