// way-pin: PIN isteklerini dogrular ve yerel Way Agent'a iletir.
// MoonlightWeb'in localhost-only admin API'sine Render sunucusu erisemez.
// Admin anahtari yalnizca Agent <-> Render arasinda kullanilir; MoonlightWeb anahtari Agent'tan cikmaz.
const http = require("http");
const crypto = require("crypto");

const PORT = process.env.PORT || 3000;
const SITE_PASSWORD = process.env.SITE_PASSWORD;
const AGENT_KEY = process.env.AGENT_KEY || process.env.ADMIN_KEY;
const ALLOWED_ORIGINS = (process.env.ALLOWED_ORIGINS || "https://waybatt.github.io,https://way-hplm.onrender.com")
  .split(",").map(s => s.trim()).filter(Boolean);

if (!AGENT_KEY || !SITE_PASSWORD) {
  console.error("AGENT_KEY (veya mevcut ADMIN_KEY) ile SITE_PASSWORD gerekli.");
  process.exit(1);
}

const sha = s => crypto.createHash("sha256").update(String(s)).digest();
const safeEqual = (a, b) => crypto.timingSafeEqual(sha(a), sha(b));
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

const jobs = [];
const pending = new Map();
const agentWaiters = new Set();
let lastAgentSeen = 0;
const AGENT_ONLINE_MS = 45000;
const JOB_TIMEOUT_MS = 90000;

function deliver(job) {
  const waiter = agentWaiters.values().next().value;
  if (!waiter) return false;
  agentWaiters.delete(waiter);
  clearTimeout(waiter.timer);
  if (!waiter.res.writableEnded) send(waiter.res, 200, { job: { id: job.id, action: "generate_pin" } });
  return true;
}
function dispatch() {
  while (jobs.length && agentWaiters.size) {
    const job = jobs.shift();
    if (pending.has(job.id) && !deliver(job)) jobs.unshift(job);
  }
}
function authenticateAgent(req) {
  const supplied = req.headers["x-way-agent-key"] || "";
  return typeof supplied === "string" && safeEqual(supplied, AGENT_KEY);
}
function queuePinRequest() {
  return new Promise((resolve, reject) => {
    const id = crypto.randomUUID();
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error("agent_timeout"));
    }, JOB_TIMEOUT_MS);
    pending.set(id, { resolve, reject, timer });
    jobs.push({ id });
    dispatch();
  });
}

const server = http.createServer(async (req, res) => {
  const path = (req.url || "/").split("?")[0];
  if (path === "/pin" || path === "/health") cors(req, res);
  if (req.method === "OPTIONS") { res.writeHead(204); return res.end(); }

  if (req.method === "GET" && (path === "/" || path === "/health")) {
    return send(res, 200, { ok: true, agent_online: Date.now() - lastAgentSeen < AGENT_ONLINE_MS });
  }

  if (path === "/agent/next" && req.method === "GET") {
    if (!authenticateAgent(req)) return send(res, 401, { error: "agent_unauthorized" });
    lastAgentSeen = Date.now();
    while (jobs.length) {
      const job = jobs.shift();
      if (pending.has(job.id)) return send(res, 200, { job: { id: job.id, action: "generate_pin" } });
    }
    const waiter = { res, timer: null };
    waiter.timer = setTimeout(() => {
      agentWaiters.delete(waiter);
      if (!res.writableEnded) { res.writeHead(204, { "Cache-Control": "no-store" }); res.end(); }
    }, 20000);
    agentWaiters.add(waiter);
    res.on("close", () => {
      if (agentWaiters.delete(waiter)) clearTimeout(waiter.timer);
    });
    return;
  }

  if (path === "/agent/result" && req.method === "POST") {
    if (!authenticateAgent(req)) return send(res, 401, { error: "agent_unauthorized" });
    let body;
    try { body = JSON.parse(await readBody(req, 4096) || "{}"); }
    catch (_) { return send(res, 400, { error: "bad_request" }); }
    if (typeof body.id !== "string") return send(res, 400, { error: "missing_job_id" });
    const item = pending.get(body.id);
    if (!item) return send(res, 404, { error: "job_not_found" });
    clearTimeout(item.timer);
    pending.delete(body.id);
    if (typeof body.pin === "string" && /^\\d{4,8}$/.test(body.pin)) {
      item.resolve(body.pin);
      return send(res, 200, { ok: true });
    }
    item.reject(new Error("local_pin_generation_failed"));
    return send(res, 200, { ok: true });
  }

  if (req.method !== "POST" || path !== "/pin") return send(res, 404, { error: "not_found" });
  const origin = req.headers.origin;
  if (origin && !ALLOWED_ORIGINS.includes(origin)) return send(res, 403, { error: "forbidden" });
  const ip = clientIp(req);
  if (isBlocked(ip)) return send(res, 429, { error: "too_many_attempts" });

  let body;
  try { body = JSON.parse(await readBody(req) || "{}"); }
  catch (_) { return send(res, 400, { error: "bad_request" }); }
  if (typeof body.password !== "string" || !safeEqual(body.password, SITE_PASSWORD)) {
    addFail(ip);
    return send(res, 401, { error: "wrong_password" });
  }
  if (Date.now() - lastAgentSeen >= AGENT_ONLINE_MS) return send(res, 503, { error: "agent_offline" });

  try {
    const pin = await queuePinRequest();
    return send(res, 200, { pin });
  } catch (_) {
    return send(res, 504, { error: "agent_timeout" });
  }
});

server.listen(PORT, () => console.log("way-pin relay dinliyor:", PORT));
