// Shell Desk: the watch flow in a browser. Pair, record, check, Ask, read.
// Same /v1 API as the watch; the token stays in this browser's localStorage.
"use strict";

const TOKEN_KEY = "shell.desk.token";
const AGENT_KEY = "shell.desk.agent";
const RATE = 16000;
const MAX_SECONDS = 90;
const WARN_SECONDS = 80;
const WAIT_BUDGET_MS = 300000;  // Claude Code with lookups can take a few minutes

const $ = (id) => document.getElementById(id);
const views = ["home", "recording", "waiting", "review", "conflict", "ready", "failed"];

const state = {
  token: localStorage.getItem(TOKEN_KEY),
  agents: [],
  agent: localStorage.getItem(AGENT_KEY) || "splinter",
  art: {},            // agent id -> blob URL, or null when there is none
  job: null,          // last job JSON from the service
  jobId: null,
  wav: null,
  incomplete: false,
  step: null,         // "upload" | "ask" | "retry": what Retry repeats
  ask: null,          // {agent, confirmed, text, key}
  thread: null,       // conversation this recording continues (a follow-up)
  lastThread: null,   // conversation of the answer on screen
  waitToken: 0,       // cancels an old poll loop when a new one starts
  rec: null,
  clock: {},          // job id -> what this browser measured (ms)
};

// --- API ------------------------------------------------------------------
class ApiError extends Error {
  constructor(status, body) {
    const err = (body && body.error) || {};
    super(err.message || `Error ${status}`);
    this.status = status;
    this.code = err.code || "error";
    this.retryable = !!err.retryable;
    this.extra = err;
  }
}
class Down extends Error {}

async function api(method, path, { json, body, headers = {} } = {}) {
  const h = { ...headers };
  if (state.token) h.Authorization = `Bearer ${state.token}`;
  if (json !== undefined) {
    h["Content-Type"] = "application/json";
    body = JSON.stringify(json);
  }
  let res;
  try {
    res = await fetch(path, { method, headers: h, body, cache: "no-store" });
  } catch (e) {
    throw new Down("Can't reach the Shell service. Is it running on the Mac?");
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    if (res.status === 401 && path !== "/v1/pair") unpair("This screen isn't paired any more. Pair it again.");
    throw new ApiError(res.status, data);
  }
  return data;
}

// --- views ----------------------------------------------------------------
function show(name) {
  for (const v of views) $(v).hidden = v !== name;
  state.view = name;
}

function agentById(id) {
  return state.agents.find((a) => a.id === id);
}
function nameOf(id) {
  const a = agentById(id);
  return a ? a.display_name : id ? id[0].toUpperCase() + id.slice(1) : "Shell";
}

function face(el, id) {
  const a = agentById(id);
  el.textContent = "";
  el.classList.remove("has-art");
  el.style.background = a ? a.accent : "#555";
  const url = state.art[id];
  if (url) {
    const img = document.createElement("img");
    img.src = url;
    img.alt = "";
    el.appendChild(img);
    el.classList.add("has-art");
  } else {
    el.textContent = (a ? a.display_name : "?").slice(0, 1);
  }
}

function setLink(ok, text) {
  $("link").classList.toggle("ok", ok);
  $("link-text").textContent = text;
}

function renderAgents() {
  const nav = $("agents");
  nav.textContent = "";
  for (const a of state.agents) {
    const b = document.createElement("button");
    b.className = "agent";
    b.setAttribute("aria-pressed", String(a.id === state.agent));
    const f = document.createElement("div");
    f.className = "face tiny";
    face(f, a.id);
    const t = document.createElement("div");
    const n = document.createElement("div");
    n.className = "name";
    n.textContent = a.display_name;
    const r = document.createElement("div");
    r.className = "role";
    r.textContent = a.role;
    t.append(n, r);
    b.append(f, t);
    b.addEventListener("click", () => selectAgent(a.id));
    nav.appendChild(b);
  }
  renderHome();
}

function renderHome() {
  const a = agentById(state.agent);
  face($("home-face"), state.agent);
  $("home-name").textContent = a ? a.display_name : "";
  $("home-role").textContent = a ? a.role : "";
  document.documentElement.style.setProperty("--accent", a ? a.accent : "#f2a93b");
}

function selectAgent(id) {
  if (state.view !== "home") return;
  state.agent = id;
  localStorage.setItem(AGENT_KEY, id);
  renderAgents();
}

function fail(message, retryable) {
  state.waitToken++;
  $("fail-text").textContent = message;
  $("retry").hidden = !retryable;
  show("failed");
}

function waiting(title, agentId) {
  $("wait-title").textContent = title;
  $("wait-note").textContent = "";
  $("wait-secs").textContent = "";
  face($("wait-face"), agentId || state.agent);
  show("waiting");
}

// --- startup and pairing ----------------------------------------------------
function unpair(message) {
  state.token = null;
  localStorage.removeItem(TOKEN_KEY);
  $("app").hidden = true;
  $("forget").hidden = true;
  $("pair").hidden = false;
  $("pair-error").textContent = message || "";
  setLink(false, "Not paired");
}

async function start() {
  if (!state.token) return unpair();
  $("pair").hidden = true;
  $("app").hidden = false;
  $("forget").hidden = false;
  try {
    const data = await api("GET", "/v1/agents");
    state.agents = data.agents.filter((a) => a.available);
    state.agents.sort((x, y) => (x.id !== "splinter") - (y.id !== "splinter") || y.favourite - x.favourite);
    if (!agentById(state.agent) && state.agents.length) state.agent = state.agents[0].id;
    $("demo").hidden = !state.agents.some((a) => a.demo);
    setLink(true, "Mac");
  } catch (e) {
    if (e instanceof ApiError && e.status === 401) return;
    setLink(false, e.message);
    setTimeout(start, 3000);
    return;
  }
  renderAgents();
  show("home");
  loadArt();
  loadHistory();
}

async function loadArt() {
  for (const a of state.agents) {
    if (a.id in state.art) continue;
    try {
      const res = await fetch(`/desk/art/${encodeURIComponent(a.id)}`, {
        headers: { Authorization: `Bearer ${state.token}` },
        cache: "no-store",
      });
      state.art[a.id] = res.ok ? URL.createObjectURL(await res.blob()) : null;
    } catch {
      state.art[a.id] = null;
    }
  }
  renderAgents();
}

$("pair-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const code = $("pair-code").value.replace(/[\s-]/g, "").toUpperCase();
  $("pair-error").textContent = "";
  try {
    const out = await api("POST", "/v1/pair", { json: { code, device_name: "Shell Desk" } });
    state.token = out.token;
    localStorage.setItem(TOKEN_KEY, out.token);
    $("pair-code").value = "";
    start();
  } catch (err) {
    $("pair-error").textContent = err.message;
  }
});

$("forget").addEventListener("click", () => {
  if (confirm("Unpair this screen? You'll need a new code from the Mac.")) unpair();
});

// --- recording ------------------------------------------------------------
async function startRecording(follow = false) {
  if (state.rec) return;
  if (follow) {
    if (state.view !== "ready" || !state.lastThread) return;
  } else if (state.view !== "home") {
    return;
  }
  if (!navigator.mediaDevices || !window.isSecureContext) {
    fail("The browser only allows the microphone on this Mac (127.0.0.1) or over https, such as your Tailscale address.", false);
    return;
  }
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: true },
    });
  } catch {
    fail("Shell can't use the microphone. Allow it for this page in the browser's settings.", false);
    return;
  }
  const ctx = new AudioContext();
  const source = ctx.createMediaStreamSource(stream);
  const proc = ctx.createScriptProcessor(4096, 1, 1);
  const rec = { stream, ctx, source, proc, chunks: [], started: performance.now(), timer: null };
  proc.onaudioprocess = (ev) => {
    const data = ev.inputBuffer.getChannelData(0);
    rec.chunks.push(new Float32Array(data));
    let sum = 0;
    for (let i = 0; i < data.length; i++) sum += data[i] * data[i];
    $("level").style.transform = `scaleX(${Math.min(1, Math.sqrt(sum / data.length) * 6)})`;
  };
  source.connect(proc);
  proc.connect(ctx.destination);
  state.rec = rec;
  state.thread = follow ? state.lastThread : null;
  if (follow && state.job && state.job.assigned_agent) {
    state.agent = state.job.assigned_agent; // follow up with whoever answered
    renderAgents();
  }
  $("rec-follow").hidden = !follow;
  $("rec-follow").textContent = follow ? `Follow-up for ${nameOf(state.agent)}` : "";
  $("timer").textContent = "0:00";
  show("recording");
  rec.timer = setInterval(() => {
    const s = (performance.now() - rec.started) / 1000;
    $("timer").textContent = `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
    const warn = s >= WARN_SECONDS;
    document.querySelector(".pulse").classList.toggle("warn", warn);
    $("rec-hint").textContent = warn ? "10 seconds left." : "Release Space or click Stop. Esc cancels.";
    if (s >= MAX_SECONDS) stopRecording(false);
  }, 200);
}

function teardown() {
  const rec = state.rec;
  state.rec = null;
  if (!rec) return null;
  clearInterval(rec.timer);
  rec.proc.disconnect();
  rec.source.disconnect();
  rec.stream.getTracks().forEach((t) => t.stop());
  rec.ctx.close();
  return rec;
}

function stopRecording(cancel) {
  const rec = teardown();
  if (!rec) return;
  if (cancel) return reset();
  state.wav = toWav(rec.chunks, rec.ctx.sampleRate);
  state.jobId = crypto.randomUUID();
  state.incomplete = false;
  state.ask = null;
  upload();
}

// Average-and-decimate to 16 kHz, then 16-bit PCM in a WAV container.
function toWav(chunks, rate) {
  let total = 0;
  for (const c of chunks) total += c.length;
  const input = new Float32Array(total);
  let off = 0;
  for (const c of chunks) {
    input.set(c, off);
    off += c.length;
  }
  const ratio = rate / RATE;
  const n = Math.floor(total / ratio);
  const pcm = new Int16Array(n);
  for (let i = 0; i < n; i++) {
    const a = Math.floor(i * ratio);
    const b = Math.max(a + 1, Math.floor((i + 1) * ratio));
    let s = 0;
    for (let j = a; j < b && j < total; j++) s += input[j];
    const v = Math.max(-1, Math.min(1, s / (b - a)));
    pcm[i] = v < 0 ? v * 0x8000 : v * 0x7fff;
  }
  const buf = new ArrayBuffer(44 + pcm.byteLength);
  const d = new DataView(buf);
  const str = (o, s) => [...s].forEach((ch, k) => d.setUint8(o + k, ch.charCodeAt(0)));
  str(0, "RIFF"); d.setUint32(4, 36 + pcm.byteLength, true); str(8, "WAVE");
  str(12, "fmt "); d.setUint32(16, 16, true); d.setUint16(20, 1, true); d.setUint16(22, 1, true);
  d.setUint32(24, RATE, true); d.setUint32(28, RATE * 2, true); d.setUint16(32, 2, true); d.setUint16(34, 16, true);
  str(36, "data"); d.setUint32(40, pcm.byteLength, true);
  new Int16Array(buf, 44).set(pcm);
  return new Blob([buf], { type: "audio/wav" });
}

// --- the job ----------------------------------------------------------------
async function upload() {
  state.step = "upload";
  waiting("Sending");
  const c = (state.clock[state.jobId] = state.clock[state.jobId] || {});
  const t0 = performance.now();
  if (c.stopAt === undefined) c.stopAt = t0;
  try {
    state.job = await api("PUT", `/v1/jobs/${state.jobId}/audio`, {
      body: state.wav,
      headers: {
        "Content-Type": "audio/wav",
        "X-Shell-Agent": state.agent,
        "X-Shell-Incomplete": state.incomplete ? "true" : "false",
        ...(state.thread ? { "X-Shell-Thread": state.thread } : {}),
      },
    });
  } catch (e) {
    return fail(e.message, e instanceof Down);
  }
  c.upload = performance.now() - t0;
  waiting("Transcribing");
  wait(["review", "failed", "cancelled", "expired"]);
}

async function wait(until) {
  const token = ++state.waitToken;
  const began = performance.now();
  while (token === state.waitToken) {
    const elapsed = performance.now() - began;
    // Check often at first (most results land within seconds), then back off.
    const pause = elapsed < 10000 ? 300 : elapsed < 30000 ? 1000 : 2000;
    await new Promise((r) => setTimeout(r, pause));
    if (token !== state.waitToken) return;
    try {
      state.job = await api("GET", `/v1/jobs/${state.jobId}`);
    } catch (e) {
      if (e instanceof Down && performance.now() - began < WAIT_BUDGET_MS) continue;
      return fail(e.message, e instanceof Down);
    }
    if (until.includes(state.job.state)) return present(state.job);
    // While the agent works: what it's doing ("Checking Asana") and how long it has been.
    $("wait-note").textContent = state.job.progress || "";
    const secs = Math.round((performance.now() - began) / 1000);
    $("wait-secs").textContent = secs >= 3 ? `${secs}s` : "";
    if (performance.now() - began > WAIT_BUDGET_MS) {
      return fail("This is taking too long. Check the Mac, then Retry.", true);
    }
  }
}

function present(job) {
  state.step = null;
  const c = state.clock[job.id];
  if (job.state === "review") {
    if (c && c.stopAt !== undefined && c.toReview === undefined) c.toReview = performance.now() - c.stopAt;
    $("transcript").value = job.transcript || "";
    $("incomplete").hidden = !job.incomplete;
    $("ask").textContent = `Ask ${nameOf(state.agent)}`;
    $("review-title").textContent = state.thread ? "Follow-up: check what I heard" : "Check what I heard";
    show("review");
    $("transcript").focus();
  } else if (job.state === "ready") {
    const id = job.assigned_agent || state.agent;
    state.lastThread = job.thread_id || null;
    face($("answer-face"), id);
    $("answer-agent").textContent = nameOf(id);
    $("mock").hidden = job.provider !== "mock";
    $("summary").textContent = job.summary || "";
    $("details").textContent = job.details || "";
    const gaps = job.data_gaps || [];
    $("gaps").hidden = !gaps.length;
    $("gaps").textContent = gaps.length ? `Missing: ${gaps.join("; ")}` : "";
    $("advice").textContent =
      job.action_status === "draft" ? "A draft for you to use. Nothing was sent or changed." : "Advice only. Nothing was changed.";
    if (c && c.askAt !== undefined && c.toAnswer === undefined) c.toAnswer = performance.now() - c.askAt;
    showSpeed(job.id);
    show("ready");
    loadHistory();
  } else if (job.state === "failed") {
    const err = job.error || {};
    fail(err.message || "That didn't work. Record again.", !!err.retryable);
  } else {
    show("home");
  }
}

// One line under each answer: where the time went. Browser waits + server steps.
async function showSpeed(jobId) {
  const el = $("speed");
  el.textContent = "";
  let t = {};
  try {
    t = await api("GET", `/desk/timing/${jobId}`);
  } catch {
    // older job or service: show what the browser measured
  }
  if (state.jobId !== jobId && state.view === "ready") return;
  const c = state.clock[jobId] || {};
  const s = (ms) => (ms == null ? null : `${(ms / 1000).toFixed(1)} s`);
  const parts = [];
  const inner1 = [c.upload != null && `upload ${s(c.upload)}`, t.transcribe_ms != null && `transcribe ${s(t.transcribe_ms)}`]
    .filter(Boolean).join(", ");
  if (c.toReview != null) parts.push(`Transcript in ${s(c.toReview)}${inner1 ? ` (${inner1})` : ""}`);
  else if (inner1) parts.push(`Transcript: ${inner1}`);
  const model = t.provider === "mock" ? "mock" : "Claude";
  const inner2 = t.model_ms != null ? `${model} ${s(t.model_ms)}` : "";
  if (c.toAnswer != null) parts.push(`answer in ${s(c.toAnswer)}${inner2 ? ` (${inner2})` : ""}`);
  else if (t.answer_ms != null) parts.push(`answer took ${s(t.answer_ms)}${inner2 ? ` (${inner2})` : ""}`);
  if (t.audio_seconds != null) parts.push(`${t.audio_seconds.toFixed(1)} s clip`);
  el.textContent = parts.length ? `Speed: ${parts.join(" · ")}` : "";
}

async function ask(agent, confirmed) {
  if (!state.job || state.job.state !== "review") return;
  const text = $("transcript").value.trim();
  if (!text) return fail("There's nothing to ask. Record again.", false);
  const a = state.ask;
  if (!a || a.agent !== agent || a.confirmed !== confirmed || a.text !== text) {
    state.ask = { agent, confirmed, text, key: crypto.randomUUID() }; // a new decision
  }
  sendAsk();
}

async function sendAsk() {
  state.step = "ask";
  const c = (state.clock[state.jobId] = state.clock[state.jobId] || {});
  if (c.askAt === undefined) c.askAt = performance.now();
  const { agent, confirmed, text, key } = state.ask;
  try {
    state.job = await api("POST", `/v1/jobs/${state.jobId}/ask`, {
      json: {
        text,
        selected_agent: agent,
        transcript_revision: state.job.transcript_revision,
        addressee_confirmed: confirmed,
      },
      headers: { "Idempotency-Key": key },
    });
  } catch (e) {
    if (e instanceof ApiError && e.code === "addressee_conflict") {
      const named = e.extra.addressee || "";
      $("conflict-title").textContent = `You said ${nameOf(named)}`;
      $("keep").textContent = `Keep ${nameOf(agent)}`;
      $("switch").textContent = `Ask ${nameOf(named)}`;
      $("keep").onclick = () => ask(agent, true);
      $("switch").onclick = () => ask(named, true);
      state.job = { ...state.job, state: "review" };
      return show("conflict");
    }
    return fail(e.message, e instanceof Down);
  }
  waiting(`${nameOf(agent)} is thinking`, agent);
  wait(["ready", "failed", "cancelled", "expired"]);
}

async function retry() {
  if (state.step === "upload" && state.wav) return upload();
  if (state.step === "ask" && state.ask) return sendAsk();
  if (state.job && state.job.state === "failed") {
    state.step = "retry";
    try {
      state.job = await api("POST", `/v1/jobs/${state.jobId}/retry`, {
        headers: { "Idempotency-Key": crypto.randomUUID() },
      });
    } catch (e) {
      return fail(e.message, e instanceof Down);
    }
    if (state.job.state === "received") {
      waiting("Transcribing");
      return wait(["review", "failed", "cancelled", "expired"]);
    }
    waiting(`${nameOf(state.agent)} is thinking`);
    return wait(["ready", "failed", "cancelled", "expired"]);
  }
  show("home");
}

async function discard() {
  state.waitToken++;
  if (state.jobId) api("DELETE", `/v1/jobs/${state.jobId}`).catch(() => {}); // expires anyway
  reset();
}

function reset() {
  state.waitToken++;
  state.thread = null;
  state.lastThread = null; // Done ends the conversation
  state.job = null;
  state.jobId = null;
  state.wav = null;
  state.ask = null;
  state.step = null;
  show("home");
}

// --- history ----------------------------------------------------------------
async function loadHistory() {
  let data;
  try {
    data = await api("GET", "/v1/jobs?limit=20");
  } catch {
    return;
  }
  const list = $("history");
  list.textContent = "";
  const done = data.items.filter((j) => j.state === "ready");
  $("history-empty").hidden = done.length > 0;
  for (const j of done) {
    const li = document.createElement("li");
    const b = document.createElement("button");
    const who = document.createElement("div");
    who.className = "who";
    who.textContent = nameOf(j.assigned_agent);
    who.style.color = (agentById(j.assigned_agent) || {}).accent || "";
    const what = document.createElement("div");
    what.className = "what";
    what.textContent = j.summary || j.confirmed_text || "";
    b.append(who, what);
    b.addEventListener("click", () => {
      if (state.view === "home" || state.view === "ready") {
        state.jobId = j.id;
        present(j);
      }
    });
    li.appendChild(b);
    list.appendChild(li);
  }
}

// --- controls ---------------------------------------------------------------
$("talk").addEventListener("click", () => startRecording(false));
$("stop").addEventListener("click", () => stopRecording(false));
$("cancel-rec").addEventListener("click", () => stopRecording(true));
$("ask").addEventListener("click", () => ask(state.agent, false));
$("discard").addEventListener("click", discard);
$("done").addEventListener("click", reset);
$("follow").addEventListener("click", () => startRecording(true));
$("fail-ok").addEventListener("click", reset);
$("retry").addEventListener("click", retry);

let spaceDown = false;
document.addEventListener("keydown", (e) => {
  const typing = e.target instanceof HTMLTextAreaElement || e.target instanceof HTMLInputElement;
  if (e.code === "Space" && !typing && !e.repeat) {
    e.preventDefault();
    if (state.view === "home" || state.view === "ready") {
      spaceDown = true;
      startRecording(state.view === "ready");
    }
  } else if (e.key === "Escape") {
    if (state.view === "recording") stopRecording(true);
    else if (state.view === "review") discard();
    else if (state.view === "ready" || state.view === "failed") reset();
  } else if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && state.view === "review") {
    e.preventDefault();
    ask(state.agent, false);
  }
});
document.addEventListener("keyup", (e) => {
  if (e.code === "Space" && spaceDown) {
    spaceDown = false;
    if (state.view === "recording") stopRecording(false);
  }
});

start();
