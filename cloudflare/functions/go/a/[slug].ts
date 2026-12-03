// /go/a/<адрес>?to=wa|call&l=<объявление>&t=<текст> — кнопки WhatsApp / Call на странице агента (047).
// Номера нет в самой странице (его не собрать роботом со всего сайта): выдаём по нажатию,
// считаем нажатие и ставим предел (с одного адреса — 30 номеров в час).
import { esc, isBot, rpc, SITE } from "../../../lib/zumi";
import { isSlug, loadCatalog } from "../../../lib/catalog";

const noStore = { "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow" };

export const onRequestGet: PagesFunction = async ({ request, params }) => {
  const slug = String(params.slug ?? "").toLowerCase();
  const u = new URL(request.url);
  const to = u.searchParams.get("to") === "call" ? "call" : "wa";
  const listing = u.searchParams.get("l");
  const text = (u.searchParams.get("t") ?? "").slice(0, 500);
  const back = `${SITE}/${slug}`;
  if (!isSlug(slug) || isBot(request)) return new Response(null, { status: 302, headers: { ...noStore, Location: back } });

  let num: string | null = null;
  try {
    num = await rpc<string | null>("catalog_go", {
      p_slug: slug, p_kind: to,
      p_listing: listing && /^[0-9a-f-]{36}$/i.test(listing) ? listing : null,
      p_client: request.headers.get("CF-Connecting-IP") ?? "",
    });
  } catch (e) {
    // база ещё без 047 — берём номер по-старому, чтобы кнопки не сломались
    if (String(e).includes("404")) num = (await loadCatalog(slug))?.contact ?? null;
  }
  if (!num) return new Response(null, { status: 302, headers: { ...noStore, Location: back } });

  if (to === "wa") {
    return new Response(null, {
      status: 302,
      headers: { ...noStore, Location: `https://wa.me/${num}${text ? `?text=${encodeURIComponent(text)}` : ""}` },
    });
  }
  // звонок: маленькая страница — сразу открывает набор номера, и крупная кнопка на всякий случай
  const tel = `tel:+${num}`;
  const pretty = `+${num.replace(/^(\d{3})(\d{2})(\d{3})(\d+)$/, "$1 $2 $3 $4")}`;
  const html = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow"><title>Call</title>
<style>body{margin:0;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:#FFF8F1;color:#2B2B2B;display:flex;min-height:100vh;align-items:center;justify-content:center;text-align:center}
a.b{display:block;background:#245045;color:#fff;text-decoration:none;font-weight:700;font-size:20px;border-radius:28px;padding:16px 28px;margin:18px auto 12px}
a.s{color:#245045}</style></head><body><div>
<div style="font-size:15px;color:#7A7A7A">Calling the agent</div>
<a class="b" href="${esc(tel)}">Call ${esc(pretty)}</a>
<a class="s" href="${esc(back)}">Back to the catalogue</a></div>
<script>location.href=${JSON.stringify(tel)};</script></body></html>`;
  return new Response(html, { headers: { ...noStore, "Content-Type": "text/html; charset=utf-8" } });
};
