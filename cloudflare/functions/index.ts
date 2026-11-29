// zumihome.com/ — лёгкая главная для новых посетителей, Google и слабого интернета.
// Кто уже открывал приложение (оно у него в кэше) или пришёл по ссылке с параметрами — сразу полное приложение.
import { edgeCached } from "../lib/cache";
import { homePage, wantsApp } from "../lib/home";

export const onRequestGet: PagesFunction = async (ctx) => {
  if (wantsApp(ctx.request)) return ctx.next();
  try {
    const res = await edgeCached(ctx.request, 300, homePage);
    const out = new Response(res.body, res);
    // браузер не держит главную у себя: после первого входа в приложение «/» должен открывать приложение
    out.headers.set("Cache-Control", "no-cache");
    out.headers.set("Vary", "Cookie");
    return out;
  } catch {
    return ctx.next(); // что-то сломалось — показываем обычное приложение
  }
};
