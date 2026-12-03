// Заголовки безопасности для всех страниц, которые отдают функции Cloudflare
// (главная /, /rent, /buy, /l/<id>, /agent/<id>, каталоги, /go/…, sitemap).
// Для обычных файлов сайта те же заголовки задаёт web/_headers.
//  • X-Frame-Options + frame-ancestors — сайт нельзя встроить в чужую страницу;
//  • HSTS — браузер всегда открывает сайт по https (полгода; поддомены не трогаем).
const SECURITY_HEADERS: Record<string, string> = {
  "X-Frame-Options": "DENY",
  "Content-Security-Policy": "frame-ancestors 'none'",
  "Strict-Transport-Security": "max-age=15552000",
};

export const onRequest: PagesFunction = async ({ next }) => {
  const res = await next();
  const out = new Response(res.body, res);
  for (const [k, v] of Object.entries(SECURITY_HEADERS)) {
    if (!out.headers.has(k)) out.headers.set(k, v);
  }
  return out;
};
