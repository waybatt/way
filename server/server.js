// way-pin: github pages sitesinden gelen istegi dogrular, moonlight panelinden pin uretir.
// Admin anahtari ve site sifresi sadece ortam degiskeninde durur, kodda yok.
const http = require("http");
const crypto = require("crypto");

const PORT = process.env.PORT || 3000;
const PANEL_URL = (process.env.PANEL_URL || "https://stream.moonlightweb.top").replace(/\/$/, "");
const ADMIN_KEY = process.env.ADMIN_KEY;
const SITE_PASSWORD = process.env.SITE_PASSWORD;
const ALLOWED_ORIGINS = (process.env.ALLOWED_ORIGINS || "https://waybatt.github.io,https://way-hplm.onrender.com")
  .split(",").map(s => s.trim()).filter(Boolean);

if (!ADMIN_KEY || !SITE_PASSWORD) {
  console.error("ADMIN_KEY ve SITE_PASSWORD ortam degiskenleri gerekli.");
  process.exit(1);
}

const sha = s => crypto.createHash("sha256").update(String(s)).digest();
const safeEqual = (a, b) => crypto.timingSafeEqual(sha(a), sha(b));

// kaba kuvvet korumasi: 6 haneli sifre denenemesin diye
const WINDOW_MS = 15 * 60 * 1000;
const MAX_FAILS_PER_IP = 5;
const MAX_FAILS_GLOBAL = 30;
const failsByIp = new Map();
let failsGlobal = [];

function clientIp(req) {
  const xff = req.headers["x-forwarded-for"];
  return (xff ? xff.split(",")[0].trim() : req.socket.remoteAddress) || "?";
}
function recentFails(ip) {
  const now = Date.now();
  const list = (failsByIp.get(ip) || []).filter(t => now - t < WINDOW_MS);
  failsByIp.set(ip, list);
  failsGlobal = failsGlobal.filter(t => now - t < WINDOW_MS);
  return list;
}
function isBlocked(ip) {
  return recentFails(ip).length >= MAX_FAILS_PER_IP || failsGlobal.length >= MAX_FAILS_GLOBAL;
}
function addFail(ip) {
  const now = Date.now();
  recentFails(ip).push(now);
  failsGlobal.push(now);
}

function cors(req, res) {
  const origin = req.headers.origin;
  if (origin && ALLOWED_ORIGINS.includes(origin)) {
    res.setHeader("Access-Control-Allow-Origin", origin);
    res.setHeader("Vary", "Origin");
  }
  res.setHeader("Access-Control-Allow-Methods", "POST, OPTIONS");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type");
}
function send(res, status, obj) {
  res.writeHead(status, { "Content-Type": "application/json", "Cache-Control": "no-store" });
  res.end(JSON.stringify(obj));
}
function readBody(req, limit = 2048) {
  return new Promise((resolve, reject) => {
    let data = "";
    req.on("data", c => {
      data += c;
      if (data.length > limit) { reject(new Error("too large")); req.destroy(); }
    });
    req.on("end", () => resolve(data));
    req.on("error", reject);
  });
}

// panelin cevabinda pini bul (4-8 haneli sayi, "123 456" veya "123-456" olabilir)
function findPin(v) {
  if (typeof v === "string" || typeof v === "number") {
    const s = String(v).replace(/[\s-]/g, "");
    return /^\d{4,8}$/.test(s) ? s : null;
  }
  if (v && typeof v === "object") {
    for (const k of ["pin", "code"]) {
      if (k in v) { const r = findPin(v[k]); if (r) return r; }
    }
    for (const x of Object.values(v)) { const r = findPin(x); if (r) return r; }
  }
  return null;
}

async function generatePin() {
  let url = `${PANEL_URL}/api/admin/pin/generate`;
  const panelHost = new URL(PANEL_URL).host;
  const panelProto = new URL(PANEL_URL).protocol;
  let r;
  // yonlendirmeleri kendimiz takip ediyoruz: POST, GET'e donmesin diye.
  // anahtar baska siteye sizmasin diye sadece panelin kendi adresine gidiyoruz.
  for (let hop = 0; hop < 4; hop++) {
    r = await fetch(url, {
      method: "POST",
      redirect: "manual",
      headers: {
        "Content-Type": "application/json",
        "Accept": "*/*",
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:162.0) Gecko/20100101 Firefox/162.0",
        "X-MW-Admin-Key": ADMIN_KEY,
        "Origin": PANEL_URL,
        "Referer": `${PANEL_URL}/admin`
      },
      body: "{}"
    });
    if (r.status >= 300 && r.status < 400 && r.headers.get("location")) {
      const next = new URL(r.headers.get("location"), url);
      console.log("panel yonlendirdi:", r.status, "->", next.origin + next.pathname);
      if (next.host !== panelHost || (next.protocol !== panelProto && next.protocol !== "https:")) break;
      url = next.href;
      continue;
    }
    break;
  }
  const text = await r.text();
  if (!r.ok) {
    // anahtar yazdirilmaz; sadece teshis icin durum, allow basligi ve cevabin basi
    console.error("panel hata:", r.status, "| url:", url,
      "| allow:", r.headers.get("allow"), "| server:", r.headers.get("server"),
      "| body:", text.slice(0, 200).replace(/\s+/g, " "));
  }
  let json = null;
  try { json = JSON.parse(text); } catch (e) {}
  return { status: r.status, text, pin: json ? findPin(json) : findPin(text) };
}

const server = http.createServer(async (req, res) => {
  cors(req, res);
  const path = (req.url || "/").split("?")[0];

  if (req.method === "OPTIONS") { res.writeHead(204); return res.end(); }
  if (req.method === "GET" && (path === "/" || path === "/health")) {
    return send(res, 200, { ok: true });
  }
  if (req.method !== "POST" || path !== "/pin") return send(res, 404, { error: "not_found" });

  // baska siteler kullanamasin
  const origin = req.headers.origin;
  if (origin && !ALLOWED_ORIGINS.includes(origin)) return send(res, 403, { error: "forbidden" });

  const ip = clientIp(req);
  if (isBlocked(ip)) return send(res, 429, { error: "too_many_attempts" });

  let body;
  try { body = JSON.parse(await readBody(req) || "{}"); }
  catch (e) { return send(res, 400, { error: "bad_request" }); }

  if (typeof body.password !== "string" || !safeEqual(body.password, SITE_PASSWORD)) {
    addFail(ip);
    return send(res, 401, { error: "wrong_password" });
  }

  try {
    const out = await generatePin();
    if (out.status < 200 || out.status >= 300) {
      console.error("panel hata:", out.status);
      return send(res, 502, { error: "panel_error", status: out.status });
    }
    if (!out.pin) {
      console.error("panel cevabinda pin bulunamadi");
      return send(res, 502, { error: "no_pin_in_response" });
    }
    return send(res, 200, { pin: out.pin });
  } catch (e) {
    console.error("panele ulasilamadi:", e.message);
    return send(res, 502, { error: "panel_unreachable" });
  }
});

server.listen(PORT, () => console.log("way-pin dinliyor:", PORT));
