.pragma library

// Pure helpers for the Agent Relay widget: they turn the CLI's
// `agent-relay status --json` output into a clean object and decide when to
// notify. Nothing here touches files or processes, so tests/model.test.js can
// run it under node.

var ID_RE = /^[a-z][a-z0-9-]{0,31}$/
var MEMORY_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$/
var CONTEXT_RE = /^[0-9a-f]{24}$/

function text(v, max) {
  if (typeof v !== "string") return ""
  return v.replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, max || 80)
}

function validId(v) { return typeof v === "string" && ID_RE.test(v) }
function validMemory(v) { return typeof v === "string" && MEMORY_RE.test(v) }
function validContextId(v) { return typeof v === "string" && CONTEXT_RE.test(v) }

function cleanDir(v, home) {
  var s = text(v, 400)
  if (s === "") return ""
  if (typeof home === "string" && home.indexOf("/") === 0) {
    var h = home.replace(/\/+$/, "")
    if (s === "~") s = h
    else if (s.indexOf("~/") === 0) s = h + s.slice(1)
  }
  if (s.indexOf("/") !== 0 || /(?:^|\/)\.\.?(?:\/|$)/.test(s)) return ""
  return s.length > 1 ? s.replace(/\/+$/, "") : s
}

// A handoff file Relay wrote: an absolute path ending in .relay/handoff-*.md,
// with no "." or ".." segments.
var HANDOFF_RE = /^\/(?:[^\/\0]+\/)*\.relay\/handoff-[A-Za-z0-9-]+\.md$/
function isHandoffPath(v) {
  return typeof v === "string" && v.length < 1000 && HANDOFF_RE.test(v) && !/\/\.\.?\//.test(v)
}

function pct(v) {
  var n = Number(v)
  if (!isFinite(n)) return 0
  return Math.max(0, Math.min(100, Math.round(n)))
}

function cleanAgent(a) {
  if (!a || typeof a !== "object" || !validId(a.id)) return null
  return {
    id: a.id,
    name: text(a.name, 40) || a.id,
    installed: a.installed === true,
    hasLimits: a.hasLimits === true,
    percent: pct(a.percent),
    window: text(a.window, 40),
    resetsAt: text(a.resetsAt, 40),
    stale: a.stale === true,
    over: a.over === true
  }
}

function cleanHandoff(h) {
  if (!h || typeof h !== "object" || !validId(h.from) || !validId(h.to)) return null
  var v = text(h.via, 20)
  return {
    at: text(h.at, 40),
    from: h.from,
    to: h.to,
    dir: text(h.dir, 400),
    file: text(h.file, 500),
    contextId: validContextId(h.contextId) ? h.contextId : "",
    via: ["t3", "desktop", "terminal", "none"].indexOf(v) >= 0 ? v : ""
  }
}

function parseLog(raw) {
  var list
  try { list = JSON.parse(raw) } catch (e) { return [] }
  if (!Array.isArray(list)) return []
  var out = []
  for (var i = 0; i < list.length && out.length < 30; i++) {
    var h = cleanHandoff(list[i])
    if (h) out.push(h)
  }
  return out
}

// Extracts and validates this plugin's settings from ~/.config/omarchy/shell.json.
function parseWidgetSettings(raw, pluginId) {
  var def = {
    mock: false,
    threshold: 90,
    order: "claude codex opencode pi",
    refreshSec: 30,
    activeWindowMin: 120,
    autoHandoff: false,
    autoHandoffDirs: [],
    via: "t3",
    memory: "",
    handoffMaxAgeDays: 0
  }
  if (typeof raw !== "string" || raw.trim() === "" || typeof pluginId !== "string" || pluginId === "") return def
  var cfg
  try { cfg = JSON.parse(raw) } catch (e) { return def }
  var layout = cfg && cfg.bar && cfg.bar.layout
  if (!layout || typeof layout !== "object") return def
  var entry = null
  var keys = Object.keys(layout)
  for (var k = 0; k < keys.length && !entry; k++) {
    var arr = layout[keys[k]]
    if (!Array.isArray(arr)) continue
    for (var i = 0; i < arr.length; i++) {
      if (arr[i] && typeof arr[i] === "object" && arr[i].id === pluginId) {
        entry = arr[i]
        break
      }
    }
  }
  if (!entry) return def
  var thr = Math.round(Number(entry.threshold))
  var ref = Math.round(Number(entry.refreshSec))
  var win = Math.round(Number(entry.activeWindowMin))
  var age = Math.round(Number(entry.handoffMaxAgeDays))
  var ids = typeof entry.order === "string"
    ? entry.order.split(/\s+/).filter(function(id) { return validId(id) })
    : []
  var dirs = []
  if (Array.isArray(entry.autoHandoffDirs)) {
    for (var j = 0; j < entry.autoHandoffDirs.length && dirs.length < 32; j++) {
      var d = text(entry.autoHandoffDirs[j], 400)
      if (d !== "" && (d.indexOf("/") === 0 || d.indexOf("~/") === 0 || d === "~") && !/(?:^|\/)\.\.?(?:\/|$)/.test(d)) {
        dirs.push(d)
      }
    }
  }
  var via = String(entry.via || "t3")
  var mem = typeof entry.memory === "string" ? entry.memory.trim() : ""
  return {
    mock: entry.mock === true,
    threshold: isFinite(thr) && thr >= 1 && thr <= 100 ? thr : 90,
    order: ids.length > 0 ? ids.slice(0, 16).join(" ") : def.order,
    refreshSec: isFinite(ref) ? Math.max(5, Math.min(600, ref)) : 30,
    activeWindowMin: isFinite(win) && win >= 5 && win <= 1440 ? win : 120,
    autoHandoff: entry.autoHandoff === true,
    autoHandoffDirs: dirs,
    via: ["t3", "desktop", "terminal"].indexOf(via) >= 0 ? via : "t3",
    memory: validMemory(mem) ? mem : "",
    handoffMaxAgeDays: isFinite(age) && age >= 0 && age <= 3650 ? age : 0
  }
}

// Minutes elapsed since an ISO timestamp (0 if invalid or future).
function minutesSince(iso, now) {
  var t = Date.parse(iso)
  if (!isFinite(t)) return 0
  return Math.max(0, Math.round((now - t) / 60000))
}

// The status object, or null when the output isn't a status this widget
// understands.
function parseStatus(raw) {
  var s
  try { s = JSON.parse(raw) } catch (e) { return null }
  if (!s || typeof s !== "object" || !Array.isArray(s.agents)) return null
  var agents = []
  for (var i = 0; i < s.agents.length && agents.length < 32; i++) {
    var a = cleanAgent(s.agents[i])
    if (a) agents.push(a)
  }
  var current = validId(s.current) ? s.current : ""
  var next = validId(s.next) ? s.next : ""
  var activeDir = cleanDir(s.activeDir)
  var activeSession = activeDir !== "" ? text(s.activeSession, 500) : ""
  var contextId = activeDir !== "" && validContextId(s.contextId) ? s.contextId : ""
  var approvedDirs = []
  if (Array.isArray(s.approvedDirs)) {
    for (var j = 0; j < s.approvedDirs.length && approvedDirs.length < 32; j++) {
      var d = cleanDir(s.approvedDirs[j])
      if (d !== "" && approvedDirs.indexOf(d) < 0) approvedDirs.push(d)
    }
  }
  return {
    mode: s.mode === "mock" ? "mock" : "real",
    threshold: pct(s.threshold) || 90,
    current: current,
    activeDir: activeDir,
    activeSession: activeSession,
    contextId: contextId,
    approvedDirs: approvedDirs,
    next: next,
    alert: s.alert === true && current !== "",
    agents: agents,
    lastHandoff: cleanHandoff(s.lastHandoff)
  }
}

function find(status, id) {
  if (!status || !id) return null
  for (var i = 0; i < status.agents.length; i++)
    if (status.agents[i].id === id) return status.agents[i]
  return null
}

// Agents the current one can hand off to: installed, not itself, and not
// near their own limit. The suggested one comes first.
function targets(status) {
  if (!status) return []
  var list = status.agents.filter(function(a) {
    return a.installed && a.id !== status.current && !a.over
  })
  list.sort(function(x, y) { return (y.id === status.next) - (x.id === status.next) })
  return list
}

// The key of the alert that should notify now, or "" when nothing should.
// One notification per crossing: the same agent staying over the threshold
// doesn't notify again; dropping back under it and crossing again does.
function alertKey(status) {
  if (!status || !status.alert) return ""
  return status.mode + ":" + status.current + ":" + (status.activeDir || "")
}

function shouldNotify(status, lastKey) {
  var key = alertKey(status)
  return key !== "" && key !== lastKey
}

// Automatic handoff without confirmation is only allowed when an active
// project is bound and either mock mode is active or the project is explicitly
// listed in approvedDirs (exact match after normalization).
function canAutoHandoff(status, approvedDirs, home) {
  if (!status || !status.alert || !status.next || !status.activeDir || !status.contextId) return false
  if (status.mode === "mock") return true
  var h = cleanDir(home)
  var combined = []
  if (Array.isArray(status.approvedDirs)) combined = combined.concat(status.approvedDirs)
  if (Array.isArray(approvedDirs)) combined = combined.concat(approvedDirs)
  for (var i = 0; i < combined.length; i++) {
    var d = cleanDir(combined[i], h)
    if (d !== "" && d === status.activeDir) return true
  }
  return false
}

// "2026-12-08T17:22:06+00:00" → minutes until then (0 when past or unknown).
function minutesUntil(iso, now) {
  var t = Date.parse(iso)
  if (!isFinite(t)) return 0
  return Math.max(0, Math.round((t - now) / 60000))
}

// Minutes → a translation key and its numbers: "19d 4h" past two days,
// "1h 12m" past an hour, "45m" below that.
function durationParts(m) {
  if (m >= 2 * 24 * 60) {
    var h = Math.floor(m / 60)
    return h % 24 === 0 ? ["duration.d", Math.floor(h / 24)] : ["duration.dh", Math.floor(h / 24), h % 24]
  }
  if (m >= 60) return ["duration.hm", Math.floor(m / 60), m % 60]
  return ["duration.m", m]
}
