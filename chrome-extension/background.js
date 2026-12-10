// Claude Usage Bar Bridge
// Every minute: read claude.ai usage with your existing Chrome sign-in,
// then POST it to the widget listening on http://localhost:47321 (this PC only).
const WIDGET = "http://localhost:47321/usage";

async function getOrg() {
  const { org } = await chrome.storage.local.get("org");
  if (org) return org;
  const r = await fetch("https://claude.ai/api/organizations", { credentials: "include" });
  if (!r.ok) throw Object.assign(new Error("organizations " + r.status), { status: r.status });
  const orgs = await r.json();
  const o = orgs.find(x => (x.capabilities || []).includes("chat")) || orgs[0];
  if (!o) throw new Error("no organization");
  await chrome.storage.local.set({ org: o.uuid });
  return o.uuid;
}

async function poll() {
  let payload;
  try {
    const org = await getOrg();
    const r = await fetch(`https://claude.ai/api/organizations/${org}/usage`, { credentials: "include" });
    if (!r.ok) {
      if ([403, 404].includes(r.status)) await chrome.storage.local.remove("org");
      payload = { ok: false, status: r.status };
    } else {
      payload = { ok: true, status: 200, usage: await r.json() };
    }
  } catch (e) {
    payload = { ok: false, status: e.status || 0, error: String(e) };
  }
  try {
    await fetch(WIDGET, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Claude-Usage-Bar": "1" },
      body: JSON.stringify(payload)
    });
  } catch (_) { /* widget not running */ }
}

chrome.alarms.create("poll", { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener(a => { if (a.name === "poll") poll(); });
chrome.runtime.onStartup.addListener(poll);
chrome.runtime.onInstalled.addListener(poll);
