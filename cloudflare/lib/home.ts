// Лёгкая главная (zumihome.com/) и лёгкий поиск (zumihome.com/search).
// ~40–60 КБ HTML вместо ~5 МБ приложения: открывается за 1–2 секунды даже на 3G и слабом телефоне.
// Полное приложение (карта, чат, избранное, кабинет) — по кнопке, а у кого оно уже открывалось — сразу.
import { areas } from "./areas";
import { ITEM_COLS, Item, itemCard, shell } from "./catalog";
import { BUILD } from "./config";
import { esc, sb, SITE, slug } from "./zumi";

type Area = Awaited<ReturnType<typeof areas>>[number];

export const APP = "/?app=1";

const TYPES: [string, string][] = [["", "Any type"], ["house", "Houses"], ["apartment", "Flats"], ["room", "Rooms"],
  ["land", "Plots"], ["commercial", "Commercial"]];
const BEDS = ["", "1", "2", "3", "4", "5"];

export type Query = { deal: "rent" | "sale"; type: string; area: string; beds: number; max: number; page: number };

export function parseQuery(u: URL): Query {
  const g = (k: string) => (u.searchParams.get(k) ?? "").trim().toLowerCase();
  const type = TYPES.some(([v]) => v && v === g("type")) ? g("type") : "";
  const num = (k: string, hi: number) => { const n = Math.floor(Number(g(k).replace(/[^0-9]/g, ""))); return n > 0 && n <= hi ? n : 0; };
  return {
    deal: g("deal") === "sale" || g("deal") === "buy" ? "sale" : "rent",
    type, area: /^[a-z0-9-]{1,60}$/.test(g("area")) ? g("area") : "",
    beds: num("beds", 9), max: num("max", 1_000_000_000), page: Math.min(num("page", 50) || 1, 50),
  };
}

// Форма поиска: работает без JavaScript (обычная отправка формы)
export function searchForm(all: Area[], q: Partial<Query> = {}) {
  const deal = q.deal ?? "rent";
  const opt = (v: string, label: string, on: boolean) => `<option value="${esc(v)}"${on ? " selected" : ""}>${esc(label)}</option>`;
  return `<form class="sf" action="/search" method="get">
<div class="dl"><label><input type="radio" name="deal" value="rent"${deal === "rent" ? " checked" : ""}><span>Rent</span></label><label><input type="radio" name="deal" value="sale"${deal === "sale" ? " checked" : ""}><span>Buy</span></label></div>
<div class="row">
<label class="f"><small>Area</small><select name="area">${opt("", "All areas", !q.area)}${all.map((a) => opt(slug(a.name), a.name, q.area === slug(a.name))).join("")}</select></label>
<label class="f"><small>Type</small><select name="type">${TYPES.map(([v, l]) => opt(v, l, (q.type ?? "") === v)).join("")}</select></label>
<label class="f s"><small>Bedrooms</small><select name="beds">${BEDS.map((b) => opt(b, b ? `${b}+` : "Any", String(q.beds || "") === b)).join("")}</select></label>
<label class="f s"><small>Max price (K)</small><input name="max" inputmode="numeric" placeholder="Any" value="${q.max ? esc(q.max) : ""}"></label>
</div>
<button type="submit">Search homes</button>
</form>`;
}

const CSS = `<style>
body{padding-bottom:76px}
.top{padding-bottom:26px}
.top .nav{display:flex;gap:16px;align-items:center}.top .nav a{color:#fff;text-decoration:none;font-weight:600;font-size:14px;opacity:.9}
.hero{padding:26px 0 4px}.hero h1{margin:0;font-size:30px;line-height:1.15;letter-spacing:-.3px}
.hero p{margin:8px 0 0;opacity:.85;font-size:16px}
.sf{background:#fff;border-radius:22px;padding:16px;margin-top:-4px;box-shadow:0 8px 28px rgba(30,74,63,.12);color:#1F2A26}
.home .sf{margin-top:18px}
.dl{display:inline-flex;background:#EFE9E1;border-radius:22px;padding:4px;margin-bottom:12px}
.dl input{position:absolute;opacity:0;pointer-events:none}
.dl span{display:block;padding:8px 22px;border-radius:18px;font-weight:700;font-size:15px;color:#4A5651;cursor:pointer}
.dl input:checked+span{background:#1E4A3F;color:#fff}
.dl input:focus-visible+span{outline:2px solid #F07A5A}
.row{display:grid;grid-template-columns:1.4fr 1fr .8fr .9fr;gap:10px}
.f small{display:block;color:#6E7A74;font-size:12px;font-weight:600;margin:0 0 3px 4px}
.f select,.f input{width:100%;font:inherit;font-size:16px;padding:11px 12px;border:1px solid #E2DBD1;border-radius:14px;background:#FBF7F2;color:#1F2A26;-webkit-appearance:none;appearance:none}
.sf button{margin-top:12px;width:100%;border:0;background:#F07A5A;color:#fff;font:inherit;font-weight:700;font-size:16px;padding:14px;border-radius:26px;cursor:pointer}
.chips{display:flex;flex-wrap:wrap;gap:8px}.chips a{background:#fff;color:#245045;text-decoration:none;padding:7px 13px;border-radius:16px;font-size:14px;font-weight:500;border:1px solid #EAE3D9}
.chips a b{color:#9AA49F;font-weight:500;margin-left:4px}
.more{display:inline-block;margin-top:14px;color:#245045;font-weight:700;text-decoration:none}
.trust{display:grid;grid-template-columns:repeat(3,1fr);gap:12px;margin-top:34px}
.trust div{background:#fff;border-radius:18px;padding:16px}.trust b{display:block;color:#1E4A3F;margin-bottom:4px}
.trust span{color:#4A5651;font-size:14px}
.agents{display:flex;gap:16px;align-items:center;justify-content:space-between;flex-wrap:wrap;background:#1E4A3F;color:#fff;border-radius:22px;padding:20px 22px;margin-top:26px}
.agents h3{margin:0 0 4px;font-size:19px}.agents p{margin:0;opacity:.85;font-size:14.5px}
.agents a{background:#fff;color:#1E4A3F;text-decoration:none;font-weight:700;padding:11px 20px;border-radius:24px;white-space:nowrap}
.pager{display:flex;justify-content:space-between;margin-top:20px}.pager a{color:#245045;font-weight:700;text-decoration:none;background:#fff;padding:10px 18px;border-radius:20px}
.cta a.app{font-size:15px}
@media(max-width:720px){.row{grid-template-columns:1fr 1fr}.hero h1{font-size:26px}.trust{grid-template-columns:1fr}}
</style>`;

// Открыть полное приложение: на хорошем интернете — тихо подгружаем его заранее, чтобы кнопка открывала сразу.
// Ссылки после входа через Google/почту (#access_token…) отдаём приложению.
const SCRIPT = `<script>
(function(){
if(/access_token|error_description|type=recovery/.test(location.hash)){location.replace('/?app=1'+location.hash);return;}
var c=navigator.connection||{};
if(c.saveData||/(^|-)2g|3g/.test(c.effectiveType||''))return;
setTimeout(function(){['/flutter_bootstrap.js?v=${BUILD}','/main.dart.js?v=${BUILD}'].forEach(function(h){var l=document.createElement('link');l.rel='prefetch';l.href=h;document.head.appendChild(l);});},4000);
})();
</script>`;

const header = (extra = "") => `<div class="bar"><a class="logo" href="/">ZUMI</a><div class="nav">${extra}<a href="/agents">For agents</a><a href="/?open=listings">Sign in</a></div></div>`;
const footer = `<div class="foot">Zumi — homes to rent and buy in Zambia<br><a href="/rent">Rent by area</a> · <a href="/buy">Buy by area</a> · <a href="/agents">For agents</a> · <a href="/terms.html">Terms</a> · <a href="/privacy.html">Privacy</a><br><br><a class="made" href="${APP}">Open the full Zumi app</a></div>`;
const bar = `<div class="cta"><div class="wrap"><a class="app" href="${APP}">Open full Zumi — map, chat, saved homes</a></div></div>`;

// не показываем копии одного дома (группы повторов из 042)
const LEAD = "&or=(dup_lead.is.null,dup_lead.eq.true)";

export async function homePage(): Promise<Response> {
  const [all, list] = await Promise.all([
    areas(),
    sb<Item[]>(`property_feed?select=${ITEM_COLS}&status=eq.active&is_fresh=eq.true&property_type=neq.room${LEAD}&order=is_promoted.desc,created_at.desc&limit=60`).catch(() => [] as Item[]),
  ]);
  const rent = list.filter((p) => p.deal_type === "rent").slice(0, 8);
  const sale = list.filter((p) => p.deal_type !== "rent").slice(0, 4);
  // районы, где сейчас больше всего объявлений
  const count = new Map<string, number>();
  for (const p of list) if (p.area_name) count.set(p.area_name, (count.get(p.area_name) ?? 0) + 1);
  const known = new Set(all.map((a) => a.name));
  const top = [...count.entries()].filter(([n]) => known.has(n)).sort((a, b) => b[1] - a[1]).slice(0, 12);
  const extra = all.filter((a) => !count.has(a.name)).slice(0, Math.max(0, 12 - top.length));

  const body = `<div class="top"><div class="wrap">${header()}
<div class="hero"><h1>Find your next home in Zambia</h1><p>Houses, flats and plots from verified agents and owners. No fees for tenants.</p></div>
</div></div>
<div class="wrap home">
${searchForm(all)}
<div class="sec"><h2>Popular areas</h2></div>
<div class="chips">${top.map(([n, k]) => `<a href="/rent/${slug(n)}">${esc(n)}<b>${k}</b></a>`).join("")}${extra.map((a) => `<a href="/rent/${slug(a.name)}">${esc(a.name)}</a>`).join("")}<a href="/rent">All areas →</a></div>
${rent.length ? `<div class="sec"><h2>New homes to rent</h2></div><div class="grid">${rent.map((p) => itemCard(p)).join("")}</div><a class="more" href="/search?deal=rent">See all homes to rent →</a>` : ""}
${sale.length ? `<div class="sec"><h2>For sale</h2></div><div class="grid">${sale.map((p) => itemCard(p)).join("")}</div><a class="more" href="/search?deal=sale">See all homes for sale →</a>` : ""}
<div class="trust">
<div><b>✓ Real people</b><span>Every listing shows who posts it — owner or agent. Agents show their ZIEA licence.</span></div>
<div><b>✓ Checked listings</b><span>The Zumi team checks new listings and removes copies and scams.</span></div>
<div><b>✓ Stay safe</b><span>Never pay a deposit or viewing fee before you see the house and the agreement.</span></div>
</div>
<div class="agents"><div><h3>Are you an agent or a landlord?</h3><p>List for free and get your own catalogue link to share with clients.</p></div><a href="/agents">Start for free</a></div>
${footer}
</div>${SCRIPT}`;

  return shell({
    type: "website",
    title: "Zumi — houses and flats to rent and buy in Lusaka and Zambia",
    description: "Find houses, flats and plots to rent or buy in Lusaka and across Zambia. Verified agents and owners, real photos, no fees for tenants.",
    url: `${SITE}/`, body: CSS + body, bar,
    jsonld: {
      "@context": "https://schema.org", "@type": "WebSite", name: "Zumi", url: `${SITE}/`,
      potentialAction: { "@type": "SearchAction", target: `${SITE}/search?area={area}`, "query-input": "required name=area" },
    },
  });
}

const PER_PAGE = 24;
const TYPE_WORD: Record<string, string> = { house: "Houses", apartment: "Flats", room: "Rooms", land: "Plots", commercial: "Commercial properties" };

export async function searchPage(url: URL): Promise<Response> {
  const q = parseQuery(url);
  const all = await areas();
  const area = q.area ? all.find((a) => slug(a.name) === q.area) : undefined;

  let path = `property_feed?select=${ITEM_COLS}&status=eq.active&is_fresh=eq.true&deal_type=eq.${q.deal}${LEAD}`;
  path += q.type ? `&property_type=eq.${q.type}` : "&property_type=neq.room";
  if (area) path += `&area_id=eq.${area.id}`;
  if (q.beds) path += `&bedrooms=gte.${q.beds}`;
  if (q.max) path += `&currency=eq.ZMW&price=lte.${q.max}`;
  path += `&order=is_promoted.desc,created_at.desc&limit=${PER_PAGE + 1}&offset=${(q.page - 1) * PER_PAGE}`;
  const rows = q.area && !area ? [] : await sb<Item[]>(path).catch(() => [] as Item[]);
  const list = rows.slice(0, PER_PAGE);
  const hasNext = rows.length > PER_PAGE;

  const what = (q.beds ? `${q.beds}+ bedroom ` : "") + (q.type ? TYPE_WORD[q.type] ?? "Homes" : "Homes").toLowerCase();
  const h1 = `${what} ${q.deal === "rent" ? "to rent" : "for sale"}${area ? ` in ${area.name}` : ""}${q.max ? ` up to K${q.max.toLocaleString("en-US")}` : ""}`
    .replace(/^./, (c) => c.toUpperCase());
  const link = (page: number) => {
    const u = new URLSearchParams();
    u.set("deal", q.deal);
    if (q.area) u.set("area", q.area);
    if (q.type) u.set("type", q.type);
    if (q.beds) u.set("beds", String(q.beds));
    if (q.max) u.set("max", String(q.max));
    if (page > 1) u.set("page", String(page));
    return `/search?${u}`;
  };
  const empty = `<div class="empty">Nothing found with these filters yet. Try another area, a higher price or fewer bedrooms.<br><br>
${area ? `<a href="/${q.deal === "rent" ? "rent" : "buy"}/${slug(area.name)}">All homes in ${esc(area.name)}</a> · ` : ""}<a href="${APP}">Set an alert in the Zumi app</a></div>`;

  const body = `<div class="top"><div class="wrap">${header()}</div></div>
<div class="wrap">
<div style="margin-top:16px">${searchForm(all, q)}</div>
<div class="sec"><h2>${esc(h1)}</h2></div>
${list.length ? `<div class="grid">${list.map((p) => itemCard(p)).join("")}</div>` : empty}
${q.page > 1 || hasNext ? `<div class="pager">${q.page > 1 ? `<a href="${esc(link(q.page - 1))}">← Back</a>` : "<span></span>"}${hasNext ? `<a href="${esc(link(q.page + 1))}">More homes →</a>` : ""}</div>` : ""}
<div class="safe">Never pay a deposit or viewing fee before you see the house and the agreement.</div>
${footer}
</div>${SCRIPT}`;

  const res = shell({
    type: "website", title: `${h1} | Zumi`,
    description: `${h1} — verified agents and owners on Zumi.`,
    url: `${SITE}${link(q.page)}`, image: list[0]?.image_urls?.[0], body: CSS + body, bar,
  });
  // поисковые страницы с фильтрами не индексируем (для Google есть /rent/<район>)
  res.headers.set("X-Robots-Tag", "noindex, follow");
  return res;
}

// Кто получает полное приложение сразу: открывал его раньше (cookie), пришёл по ссылке с параметрами
// (?listing=, ?open=, ?code= после входа и т.д.) или явно попросил (?app=1).
export const wantsApp = (req: Request) => {
  const u = new URL(req.url);
  if ([...u.searchParams.keys()].length > 0) return true;
  return /(?:^|;\s*)zumi_app=1/.test(req.headers.get("cookie") ?? "");
};
