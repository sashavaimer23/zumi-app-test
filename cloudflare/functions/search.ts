// zumihome.com/search?deal=rent&area=kabulonga&type=house&beds=3&max=15000 — лёгкий поиск без приложения
import { edgeCached } from "../lib/cache";
import { searchPage } from "../lib/home";

export const onRequestGet: PagesFunction = async (ctx) => {
  try {
    return await edgeCached(ctx.request, 120, () => searchPage(new URL(ctx.request.url)));
  } catch {
    return Response.redirect(new URL("/?app=1", ctx.request.url).toString(), 302);
  }
};
