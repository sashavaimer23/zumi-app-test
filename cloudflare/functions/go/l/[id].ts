// /go/l/<id> — «Contact the agent on Zumi» на лёгкой странице объявления (047):
// считаем нажатие и открываем объявление в приложении (там номер — после регистрации).
import { isBot, rpc, SITE } from "../../../lib/zumi";

export const onRequestGet: PagesFunction = async ({ request, params, waitUntil }) => {
  const id = String(params.id ?? "");
  const ok = /^[0-9a-f-]{36}$/i.test(id);
  const to = ok ? `${SITE}/?listing=${id}` : SITE;
  if (ok && !isBot(request)) {
    waitUntil(rpc("web_click", {
      p_kind: "web_listing_app", p_target: id, p_client: request.headers.get("CF-Connecting-IP") ?? "",
    }).catch(() => null));
  }
  return new Response(null, { status: 302, headers: { Location: to, "Cache-Control": "no-store", "X-Robots-Tag": "noindex" } });
};
