// Zumi — «забрать профиль» одним шагом (миграция 051) и регистрация через WhatsApp без пароля (052).
// Агент открыл ссылку-приглашение → вписал почту → отправил WhatsApp с номера из приглашения →
// сайт присылает сюда {token, code, secret, email, full_name} → мы:
//   • проверяем приглашение и что номер совпал (claim_signup_check);
//   • если у этого номера уже есть аккаунт Zumi — профиль переходит в него;
//   • иначе создаём аккаунт с этой почтой (без письма — почту подтвердят потом на странице);
//   • забираем профиль (claim_profile_as) и выдаём одноразовый вход → сайт входит сам.
// Регистрация (052): {mode: "signup", code, secret, email, full_name, role, agency_name, marketing} —
//   номер подтверждён сообщением → создаём аккаунт с уже подтверждённым номером; если у номера
//   уже есть аккаунт — просто входим в него.
// Как создать: Edge Functions → Deploy a new function → Via Editor → имя claim-signup → вставить → Deploy.
// «Verify JWT» — ВЫКЛЮЧИТЬ (человек ещё не вошёл). Новых секретов не нужно.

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

const known = ["INVITE_NOT_FOUND", "INVITE_EXPIRED", "CODE_EXPIRED", "PHONE_MISMATCH", "PHONE_TAKEN",
  "TEAM_ACCOUNT", "ACCOUNT_BLOCKED"];
const errCode = (m: string) => known.find((k) => m.includes(k)) ?? "server";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  let b: Record<string, unknown> = {};
  try { b = await req.json(); } catch { /* пусто */ }
  const token = String(b.token ?? "").trim();
  const code = String(b.code ?? "").trim();
  const secret = String(b.secret ?? "").trim();
  const email = String(b.email ?? "").trim().toLowerCase();
  const fullName = String(b.full_name ?? "").trim().slice(0, 80);
  if (String(b.mode ?? "") === "signup") return await signup(b, code, secret, email, fullName);
  if (!/^[0-9a-f]{64}$/i.test(token) || !/^\d{6}$/.test(code) || secret.length < 32) return json({ error: "bad_request" }, 400);

  const { data: chk, error: e1 } = await db.rpc("claim_signup_check", { p_token: token, p_code: code, p_secret: secret });
  if (e1) return json({ error: errCode(e1.message) }, 400);
  const phone = String(chk?.phone ?? "");
  let userId: string | null = chk?.user_id ?? null;
  let loginEmail: string | null = chk?.email ?? null;
  let isNew = false;

  if (!userId) {
    if (!/^\S+@\S+\.\S+$/.test(email)) return json({ error: "bad_email" }, 400);
    const { data: created, error: e2 } = await db.auth.admin.createUser({
      email,
      email_confirm: true, // письмо не ждём; «подтвердите почту» — потом, на странице профиля
      user_metadata: {
        full_name: fullName || chk?.name || "",
        role: "agent",
        agency_name: chk?.agency ?? null,
        terms_accepted: true,
        data_abroad_consent: true,
        data_abroad_consent_at: new Date().toISOString(),
      },
    });
    if (e2 || !created?.user) {
      const m = String(e2?.message ?? "");
      return json({ error: /already|registered|exists/i.test(m) ? "email_exists" : "server" }, 400);
    }
    userId = created.user.id;
    loginEmail = email;
    isNew = true;
  }

  const { data: drafts, error: e3 } = await db.rpc("claim_profile_as", {
    p_user: userId, p_token: token, p_phone: phone, p_code: code, p_new: isNew,
  });
  if (e3) {
    if (isNew) await db.auth.admin.deleteUser(userId!); // не оставляем пустой аккаунт
    return json({ error: errCode(e3.message) }, 400);
  }

  const { data: link, error: e4 } = await db.auth.admin.generateLink({ type: "magiclink", email: loginEmail! });
  const tokenHash = link?.properties?.hashed_token;
  if (e4 || !tokenHash) {
    console.error("generateLink failed", e4?.message);
    return json({ error: "signin_failed", drafts }, 500);
  }
  return json({ token_hash: tokenHash, drafts, existing: !isNew });
});

// ---------- 052: регистрация через WhatsApp ----------
async function signIn(email: string, extra: Record<string, unknown>) {
  const { data: link, error } = await db.auth.admin.generateLink({ type: "magiclink", email });
  const tokenHash = link?.properties?.hashed_token;
  if (error || !tokenHash) {
    console.error("generateLink failed", error?.message);
    return json({ error: "signin_failed" }, 500);
  }
  return json({ token_hash: tokenHash, ...extra });
}

async function signup(b: Record<string, unknown>, code: string, secret: string, email: string, fullName: string) {
  if (!/^\d{6}$/.test(code) || secret.length < 32) return json({ error: "bad_request" }, 400);
  const { data: chk, error: e1 } = await db.rpc("phone_signup_check", { p_code: code, p_secret: secret });
  if (e1) return json({ error: errCode(e1.message) }, 400);
  const phone = String(chk?.phone ?? "");

  // у этого номера уже есть аккаунт → номер доказан сообщением, просто входим
  if (chk?.user_id && chk?.email) {
    await db.rpc("phone_signup_use", { p_code: code });
    return await signIn(String(chk.email), { existing: true });
  }

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) return json({ error: "bad_email" }, 400);
  if (fullName.length < 2) return json({ error: "bad_name" }, 400);
  const role = ["owner", "agent", "agency"].includes(String(b.role)) ? String(b.role) : "owner";
  const agency = String(b.agency_name ?? "").trim().slice(0, 80);
  const { data: created, error: e2 } = await db.auth.admin.createUser({
    email,
    email_confirm: true, // письмо не ждём; «подтвердите почту» — потом, в профиле
    user_metadata: {
      full_name: fullName,
      role,
      phone,
      agency_name: role === "agency" ? agency : null,
      terms_accepted: true,
      data_abroad_consent: true,
      data_abroad_consent_at: new Date().toISOString(),
      marketing: b.marketing === true,
    },
  });
  if (e2 || !created?.user) {
    const m = String(e2?.message ?? "");
    return json({ error: /already|registered|exists/i.test(m) ? "email_exists" : "server" }, 400);
  }
  const userId = created.user.id;
  const { error: e3 } = await db.rpc("phone_signup_finish", { p_user: userId, p_phone: phone, p_code: code });
  if (e3) {
    await db.auth.admin.deleteUser(userId); // не оставляем аккаунт без номера
    return json({ error: errCode(e3.message) }, 400);
  }
  return await signIn(email, { existing: false });
}
