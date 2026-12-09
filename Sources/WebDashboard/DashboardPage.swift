// The family web dashboard: one self-contained page (no external assets) mirroring the app's
// Dashboard, Review and Reports views. It polls /api/state every 5 seconds.
enum DashboardPage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Auto Organizer</title>
<style>
:root {
  --bg: #f5f5f7; --card: #ffffff; --text: #1d1d1f; --muted: #6e6e73; --line: #e3e3e8;
  --accent: #3b5bdb; --green: #2f9e44; --orange: #e8590c; --red: #e03131; --blue: #1c7ed6;
}
@media (prefers-color-scheme: dark) {
  :root { --bg: #1c1c1e; --card: #2c2c2e; --text: #f2f2f7; --muted: #a1a1a6; --line: #3a3a3c;
          --accent: #748ffc; --green: #51cf66; --orange: #ff922b; --red: #ff6b6b; --blue: #4dabf7; }
}
* { box-sizing: border-box; }
body { margin: 0; font: 15px/1.45 -apple-system, BlinkMacSystemFont, "PingFang SC", "Segoe UI", sans-serif;
       background: var(--bg); color: var(--text); }
header { position: sticky; top: 0; z-index: 2; background: var(--card); border-bottom: 1px solid var(--line);
         padding: 10px 16px; display: flex; flex-wrap: wrap; gap: 8px 16px; align-items: center; }
header h1 { font-size: 17px; margin: 0; flex: 1 1 auto; }
nav { display: flex; gap: 4px; }
nav button { border: 0; background: none; color: var(--muted); font: inherit; padding: 6px 10px; border-radius: 8px; cursor: pointer; }
nav button.on { background: var(--bg); color: var(--text); font-weight: 600; }
.badge { background: var(--orange); color: #fff; border-radius: 9px; padding: 0 6px; font-size: 12px; margin-left: 4px; }
.actions { display: flex; gap: 8px; flex-wrap: wrap; }
button.act { border: 1px solid var(--line); background: var(--card); color: var(--text); font: inherit;
             padding: 6px 12px; border-radius: 8px; cursor: pointer; }
button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
button:disabled { opacity: .5; cursor: default; }
main { max-width: 1100px; margin: 0 auto; padding: 16px; }
.busy { color: var(--muted); font-size: 13px; }
.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 12px; margin-bottom: 16px; }
.tile, .card { background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 14px; }
.tile .k { font-size: 12px; color: var(--muted); }
.tile .v { font-size: 22px; font-weight: 600; margin: 2px 0; overflow-wrap: anywhere; }
.tile .d { font-size: 12px; color: var(--muted); overflow-wrap: anywhere; }
.card { margin-bottom: 14px; }
.card h2 { font-size: 15px; margin: 0 0 8px; }
.muted { color: var(--muted); }
.small { font-size: 12px; }
.path { font-size: 12px; color: var(--muted); overflow-wrap: anywhere; }
.row { display: flex; gap: 10px; align-items: baseline; justify-content: space-between; padding: 6px 0; border-top: 1px solid var(--line); }
.row:first-of-type { border-top: 0; }
.ok { color: var(--green); } .warn { color: var(--orange); } .bad { color: var(--red); } .info { color: var(--blue); }
.pill { font-size: 12px; padding: 1px 8px; border-radius: 10px; white-space: nowrap; }
.pill.Complete { background: color-mix(in srgb, var(--green) 15%, transparent); color: var(--green); }
.pill.Needs { background: color-mix(in srgb, var(--orange) 15%, transparent); color: var(--orange); }
.pill.Error { background: color-mix(in srgb, var(--red) 15%, transparent); color: var(--red); }
.pill.Downloading { background: color-mix(in srgb, var(--blue) 15%, transparent); color: var(--blue); }
.title { font-weight: 600; overflow-wrap: anywhere; }
.bar { display: flex; align-items: center; gap: 8px; font-size: 12px; margin: 2px 0; }
.bar .lbl { width: 62px; color: var(--muted); }
.bar .track { width: 140px; height: 6px; background: var(--line); border-radius: 3px; overflow: hidden; }
.bar .fill { height: 100%; border-radius: 3px; }
.blocked { color: var(--orange); font-size: 14px; margin: 6px 0; }
.controls { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; }
.controls input { flex: 1 1 260px; min-width: 0; }
input, select { font: inherit; padding: 6px 8px; border-radius: 8px; border: 1px solid var(--line); background: var(--bg); color: var(--text); }
.seg { display: flex; gap: 4px; flex-wrap: wrap; margin-bottom: 6px; }
.seg button { border: 1px solid var(--line); background: var(--bg); color: var(--text); font: inherit; font-size: 13px; padding: 3px 10px; border-radius: 8px; cursor: pointer; }
.seg button.on { background: var(--accent); color: #fff; border-color: var(--accent); }
.empty { text-align: center; color: var(--muted); padding: 40px 0; }
pre { white-space: pre-wrap; font-size: 12px; margin: 6px 0 0; }
#toast { position: fixed; bottom: 16px; left: 50%; transform: translateX(-50%); max-width: 90%; background: var(--text); color: var(--bg);
         padding: 10px 16px; border-radius: 10px; display: none; z-index: 5; }
</style>
</head>
<body>
<header>
  <h1>Auto Organizer</h1>
  <nav>
    <button data-tab="dashboard" class="on">Dashboard</button>
    <button data-tab="review">Review<span id="reviewBadge"></span></button>
    <button data-tab="reports">Reports</button>
  </nav>
  <div class="actions">
    <span id="busy" class="busy"></span>
    <button class="act" id="scanBtn">Check local folders</button>
    <button class="act" id="quarkBtn">Check Quark</button>
  </div>
</header>
<main>
  <section id="tab-dashboard"></section>
  <section id="tab-review" hidden></section>
  <section id="tab-reports" hidden></section>
</main>
<div id="toast"></div>
<script>
let state = null, tab = "dashboard";
const drafts = {};          // per review item: {guess, name, dest}, kept across refreshes
let renderedQueueKey = "";

const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const fmtTime = iso => iso ? new Date(iso).toLocaleString([], {month: "short", day: "numeric", hour: "numeric", minute: "2-digit"}) : "—";
const fmtBytes = n => { if (n == null) return ""; const u = ["B","KB","MB","GB","TB"]; let i = 0; while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; } return n.toFixed(i ? 1 : 0) + " " + u[i]; };
function toast(msg) { const t = document.getElementById("toast"); t.textContent = msg; t.style.display = "block"; clearTimeout(t._h); t._h = setTimeout(() => t.style.display = "none", 4500); }

async function api(path, body) {
  const r = await fetch(path, body === undefined ? {} : {method: "POST", headers: {"Content-Type": "application/json"}, body: JSON.stringify(body)});
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || ("HTTP " + r.status));
  return j;
}

async function refresh() {
  try { state = await api("api/state"); render(); }
  catch (e) { document.getElementById("busy").textContent = "Cannot reach the organizer"; }
}

function render() {
  const s = state;
  document.getElementById("busy").textContent = s.busy || "";
  document.getElementById("scanBtn").disabled = !!s.busy;
  document.getElementById("quarkBtn").disabled = !!s.busy;
  document.getElementById("reviewBadge").innerHTML = s.queue.length ? `<span class="badge">${s.queue.length}</span>` : "";
  renderDashboard(s);
  renderReports(s);
  // Rebuild review cards only when the queue changes, so typing is never interrupted.
  const key = s.queue.map(q => q.id + (q.blockedReason || "")).join("|") + "/" + !!s.busy;
  if (key !== renderedQueueKey) { renderedQueueKey = key; renderReview(s); }
}

function renderDashboard(s) {
  const counts = s.libraries.map(l => l.count);
  const total = counts.every(c => c != null) ? counts.reduce((a, b) => a + b, 0).toLocaleString() : "—";
  const emby = s.emby;
  const q = s.quark;
  const qClass = q.state === "Error" ? "bad" : (q.state === "Needs attention" ? "warn" : "ok");
  document.getElementById("tab-dashboard").innerHTML = `
    <div class="grid">
      <div class="tile"><div class="k">Emby</div>
        <div class="v ${emby && emby.connected ? "ok" : "warn"}">${emby ? (emby.connected ? "Connected" : "Offline") : "Checking…"}</div>
        <div class="d">${esc(emby ? emby.detail : "")}</div></div>
      <div class="tile"><div class="k">Needs review</div><div class="v ${s.queue.length ? "warn" : ""}">${s.queue.length}</div></div>
      <div class="tile"><div class="k">Organized media files</div><div class="v">${total}</div></div>
      <div class="tile"><div class="k">Last scan</div><div class="v">${fmtTime(s.lastScan)}</div>
        <div class="d">${s.nextRun ? "Next scheduled check " + fmtTime(s.nextRun) : "Schedule off"}</div></div>
    </div>
    <div class="card"><h2>Quark</h2>
      ${q.dryRun ? `<div class="warn small">Dry run is on: checks read and decide but never press Download.</div>` : ""}
      ${q.state ? `<div class="${qClass}"><b>${esc(q.state)}</b></div><div>${esc(q.detail)}</div>` : `<div class="muted">No Quark check has run since the app started.</div>`}
      ${q.log.length ? `<details><summary class="small muted">Steps (${q.log.length})</summary><pre>${esc(q.log.join("\n"))}</pre></details>` : ""}
      ${q.choices.length ? `<h2 style="margin-top:12px">Your call</h2>` + q.choices.map(c => `
        <div class="row" data-qname="${esc(c.name)}"><div><div><b>${esc(c.name)}</b> <span class="muted small">${esc(c.verdict)}</span></div>
          <div class="small muted">${esc(c.why)}</div></div>
          <span style="white-space:nowrap">${c.verdict === "ignored" ? "" : `<button class="act primary qdl">Download anyway</button> <button class="act qskip">Don't download</button>`}</span></div>`).join("") : ""}
      ${q.transfers.length ? `<h2 style="margin-top:12px">Active Quark downloads</h2>` + q.transfers.map(t =>
          `<div class="row"><span>${esc(t.filename)}</span><span class="muted">${fmtBytes(t.receivedBytes)}</span></div>`).join("") : ""}
    </div>
    <div class="card"><h2>Download sources</h2>
      ${s.sources.map(src => `<div class="row"><div><div>${src.available ? '<span class="ok">●</span>' : '<span class="warn">●</span>'} ${esc(src.name)}</div>
        <div class="path">${esc(src.path)}</div></div><span class="muted small">${esc(src.status)}</span></div>`).join("")}
    </div>
    <div class="card"><h2>Emby libraries</h2>
      ${s.libraries.map(l => `<div class="row"><div><div>${esc(l.name)}</div><div class="path">${esc(l.path)}</div></div>
        <span class="${l.count == null && l.error ? "warn" : "muted"} small">${l.count != null ? l.count.toLocaleString() + " files" : (l.error ? "Unreadable" : "…")}</span></div>`).join("")}
    </div>`;
}

function bar(label, v, threshold) {
  const color = v > threshold ? "var(--green)" : (v >= 60 ? "var(--orange)" : "var(--red)");
  return `<div class="bar"><span class="lbl">${label}</span><span class="track"><span class="fill" style="display:block;width:${v}%;background:${color}"></span></span><span>${v}%</span></div>`;
}

function renderReview(s) {
  const el = document.getElementById("tab-review");
  if (!s.queue.length) { el.innerHTML = `<div class="empty">Nothing to review.<br><span class="small">Clean matches (both scores above ${s.threshold}%) are organized automatically.</span></div>`; return; }
  el.innerHTML = s.queue.map(item => {
    const d = drafts[item.id] || (drafts[item.id] = {guess: 0, name: null, dest: null});
    const g = item.guesses[d.guess];
    const libs = s.libraries.filter(l => !item.paths.length || l.kind === "TV Shows");
    if (d.name === null) d.name = g ? g.name : item.name;
    if (d.dest === null || !libs.some(l => l.id === d.dest)) d.dest = (g && libs.some(l => l.id === g.destination)) ? g.destination : (libs[0] || {}).id;
    return `<div class="card" data-id="${esc(item.id)}">
      <div class="row" style="border:0;padding:0"><span class="title">${item.reviewType === "tv" ? "📺" : "🎬"} ${esc(item.name)}</span>
        <span class="muted small">${fmtBytes(item.size)}${item.episodeCount ? " · " + item.episodeCount + " episode(s)" : ""}</span></div>
      <div class="path">${esc(item.path)}</div>
      ${item.blockedReason ? `<div class="blocked">✋ ${esc(item.blockedReason)}</div>` : ""}
      ${g ? `<div style="margin-top:8px">
          ${item.guesses.length > 1 ? `<div class="seg">${item.guesses.map((x, i) => `<button data-guess="${i}" class="${i === d.guess ? "on" : ""}">${esc(x.name)}</button>`).join("")}</div>` : ""}
          ${bar("Title", g.titleConfidence, s.threshold)}${bar("Category", g.destinationConfidence, s.threshold)}
          <div class="muted small" style="margin-top:4px">${esc(g.reason)}</div>
          ${g.aliases && g.aliases.length > 1 ? `<div class="muted small">Also seen as: ${esc(g.aliases.join(" · "))}</div>` : ""}
        </div>` : `<div class="muted">No suggestion could be made from the names.</div>`}
      <div class="controls">
        <input class="name" value="${esc(d.name)}" placeholder="Organized name, e.g. Movie Name (2008)">
        <select class="dest">${libs.map(l => `<option value="${esc(l.id)}" ${l.id === d.dest ? "selected" : ""}>${esc(l.name)}</option>`).join("")}</select>
        <button class="act primary organize" ${s.busy ? "disabled" : ""}>Organize</button>
        <button class="act dismiss">Dismiss</button>
      </div></div>`;
  }).join("");
}

document.getElementById("tab-review").addEventListener("input", e => {
  const card = e.target.closest("[data-id]"); if (!card) return;
  const d = drafts[card.dataset.id];
  if (e.target.classList.contains("name")) d.name = e.target.value;
  if (e.target.classList.contains("dest")) d.dest = e.target.value;
});
document.getElementById("tab-dashboard").addEventListener("click", async e => {
  const row = e.target.closest("[data-qname]"); if (!row) return;
  const download = e.target.classList.contains("qdl");
  if (!download && !e.target.classList.contains("qskip")) return;
  const name = row.dataset.qname;
  if (download && !confirm(`Download “${name}” from Quark?\nThe app starts a Quark check now (or at the next check if one is running).`)) return;
  try { await api("api/quark/choice", {name, download}); toast(download ? "Will download: " + name : "Won't download: " + name); }
  catch (err) { toast(err.message); }
  refresh();
});
document.getElementById("tab-review").addEventListener("click", async e => {
  const card = e.target.closest("[data-id]"); if (!card) return;
  const id = card.dataset.id, d = drafts[id], item = state.queue.find(q => q.id === id);
  if (e.target.dataset.guess !== undefined) {
    d.guess = +e.target.dataset.guess; const g = item.guesses[d.guess]; d.name = g.name; d.dest = g.destination;
    renderedQueueKey = ""; render(); return;
  }
  if (e.target.classList.contains("organize")) {
    if (!d.name.trim()) { toast("Enter a name first."); return; }
    e.target.disabled = true; e.target.textContent = "Organizing…";
    try { await api("api/resolve", {id, name: d.name, destination: d.dest}); toast("Organized: " + d.name); delete drafts[id]; }
    catch (err) { toast(err.message); }
    renderedQueueKey = ""; refresh();
  }
  if (e.target.classList.contains("dismiss")) {
    if (!confirm(`Dismiss “${item.name}”?\nIts files stay where they are and it will not be suggested again.`)) return;
    try { await api("api/dismiss", {id}); toast("Dismissed"); delete drafts[id]; } catch (err) { toast(err.message); }
    renderedQueueKey = ""; refresh();
  }
});

function renderReports(s) {
  document.getElementById("tab-reports").innerHTML = s.reports.length ? s.reports.map(r => `
    <div class="card"><div class="row" style="border:0;padding:0"><b>${esc(r.type)}</b>
      <span><span class="pill ${esc(r.state.split(" ")[0])}">${esc(r.state)}</span> <span class="muted small">${fmtTime(r.time)}</span></span></div>
      <div style="overflow-wrap:anywhere">${esc(r.detail)}</div></div>`).join("") : `<div class="empty">No reports yet.</div>`;
}

document.querySelectorAll("nav button").forEach(b => b.addEventListener("click", () => {
  tab = b.dataset.tab;
  document.querySelectorAll("nav button").forEach(x => x.classList.toggle("on", x === b));
  ["dashboard", "review", "reports"].forEach(t => document.getElementById("tab-" + t).hidden = t !== tab);
}));
document.getElementById("scanBtn").addEventListener("click", async () => {
  try { await api("api/scan", {}); toast("Checking local folders…"); } catch (e) { toast(e.message); } refresh();
});
document.getElementById("quarkBtn").addEventListener("click", async () => {
  try { await api("api/quark", {}); toast("Quark check started"); } catch (e) { toast(e.message); } refresh();
});
refresh();
setInterval(refresh, 5000);
</script>
</body>
</html>
"""#
}
