// Run: node tests/model.test.js
const fs = require("fs")
const vm = require("vm")
const M = {}
const src = fs.readFileSync(__dirname + "/../Model.js", "utf8").replace(".pragma library", "")
vm.runInNewContext(src + "\nObject.assign(exports,{text,validId,validMemory,validContextId,cleanDir,isHandoffPath,pct,parseStatus,parseLog,parseWidgetSettings,find,targets,alertKey,shouldNotify,canAutoHandoff,minutesUntil,minutesSince,durationParts})", { exports: M })

const ok = {
  mode: "mock", threshold: 90, current: "mock-alpha", activeDir: "/tmp/r", activeSession: "/tmp/s.jsonl", contextId: "0123456789abcdef01234567", next: "mock-beta", alert: true,
  agents: [
    { id: "mock-alpha", name: "Mock Alpha", installed: true, hasLimits: true, percent: 95, window: "Session (5-hour)", over: true },
    { id: "mock-beta", name: "Mock Beta", installed: true, hasLimits: true, percent: 10, window: "Session (5-hour)", over: false },
    { id: "codex", name: "Codex", installed: false, hasLimits: false, percent: 0 },
    { id: "pi", name: "Pi", installed: true, hasLimits: false, percent: 0, over: false },
    { id: "../evil", name: "x", installed: true },
    "junk"
  ],
  lastHandoff: { at: "2026-12-08T14:22:06Z", from: "mock-alpha", to: "mock-beta", dir: "/tmp/r", file: "/tmp/r/.relay/h.md" }
}
const s = M.parseStatus(JSON.stringify(ok))
const quiet = M.parseStatus(JSON.stringify(Object.assign({}, ok, { alert: false })))

const cases = [
  ["parses a status", s !== null && s.mode === "mock" && s.current === "mock-alpha"],
  ["drops invalid agents", s.agents.length === 4 && !M.find(s, "../evil")],
  ["rejects bad JSON", M.parseStatus("{nope") === null],
  ["rejects a non-status", M.parseStatus('{"agents": 3}') === null],
  ["unknown mode is real", M.parseStatus('{"mode":"x","agents":[]}').mode === "real"],
  ["clamps percent", M.pct(250) === 100 && M.pct(-3) === 0 && M.pct("x") === 0],
  ["strips control characters", M.text("a\u0007b\nc", 10) === "a b c"],
  ["truncates names", M.parseStatus(JSON.stringify({ agents: [{ id: "a", name: "n".repeat(99) }] })).agents[0].name.length === 40],
  ["alert needs a current agent", M.parseStatus('{"alert":true,"current":"","agents":[]}').alert === false],
  ["bad lastHandoff is null", M.parseStatus('{"agents":[],"lastHandoff":{"from":"a b","to":"c"}}').lastHandoff === null],
  ["targets skip current, over and uninstalled", M.targets(s).map(a => a.id).join() === "mock-beta,pi"],
  ["suggested target first", M.targets(Object.assign({}, s, { next: "pi" }))[0].id === "pi"],
  ["notifies on first crossing", M.shouldNotify(s, "") === true],
  ["does not repeat for the same crossing", M.shouldNotify(s, M.alertKey(s)) === false],
  ["no alert, no notification", M.shouldNotify(quiet, "") === false && M.alertKey(quiet) === ""],
  ["a new current agent notifies again", M.shouldNotify(Object.assign({}, s, { current: "mock-beta" }), M.alertKey(s)) === true],
  ["minutes until reset", M.minutesUntil("2026-12-08T17:00:00Z", Date.parse("2026-12-08T16:00:00Z")) === 60],
  ["minutes below an hour", JSON.stringify(M.durationParts(45)) === '["duration.m",45]'],
  ["hours and minutes", JSON.stringify(M.durationParts(72)) === '["duration.hm",1,12]'],
  ["a day and a half stays in hours", JSON.stringify(M.durationParts(36 * 60)) === '["duration.hm",36,0]'],
  ["days and hours past two days", JSON.stringify(M.durationParts(19 * 1440 + 4 * 60 + 30)) === '["duration.dh",19,4]'],
  ["whole days drop the hours", JSON.stringify(M.durationParts(5 * 1440 + 20)) === '["duration.d",5]'],
  ["opens a handoff file", M.isHandoffPath("/home/u/proj/.relay/handoff-20261208-101010-Ab12Cd.md") === true],
  ["does not open other paths", ["/etc/passwd", "relative/.relay/handoff-1.md", "/p/.relay/../x/.relay/handoff-1.md",
    "/p/.relay/handoff-1.md.desktop", "/p/.relay/handoff.md", "", null].every(p => M.isHandoffPath(p) === false)],
  ["past or bad reset is 0", M.minutesUntil("bad", 0) === 0 && M.minutesUntil("2000-01-01T00:00:00Z", Date.now()) === 0],
  ["accepts valid memory names", ["cachly", "mem0", "my_mem-1.0"].every(v => M.validMemory(v) === true)],
  ["rejects invalid memory names", ["", "-flag", "a b", "../x", "a".repeat(41), null].every(v => M.validMemory(v) === false)],
  ["parses bound activeDir and activeSession", s.activeDir === "/tmp/r" && s.activeSession === "/tmp/s.jsonl" && s.contextId === "0123456789abcdef01234567"],
  ["rejects invalid contextId", M.validContextId("0123456789abcdef01234567") === true && ["", "short", "../etc/passwd", "ZZZZZZZZZZZZZZZZZZZZZZZZ"].every(v => M.validContextId(v) === false)],
  ["drops traversal activeDir and its session", (() => {
    const bad = M.parseStatus(JSON.stringify(Object.assign({}, ok, { activeDir: "/tmp/../etc", activeSession: "/tmp/s.jsonl" })))
    return bad.activeDir === "" && bad.activeSession === ""
  })()],
  ["a different project notifies again", M.shouldNotify(Object.assign({}, s, { activeDir: "/tmp/other" }), M.alertKey(s)) === true],
  ["autoHandoff requires an approved project in real mode", (() => {
    const r = M.parseStatus(JSON.stringify(Object.assign({}, ok, { mode: "real", activeDir: "/home/u/work-private" })))
    return M.canAutoHandoff(r, [], "/home/u") === false
      && M.canAutoHandoff(r, ["~/work"], "/home/u") === false
      && M.canAutoHandoff(r, ["~/work-private"], "/home/u") === true
      && M.canAutoHandoff(r, ["/home/u/work-private/"], "/home/u") === true
  })()],
  ["autoHandoff refuses when no project is bound", (() => {
    const r = M.parseStatus(JSON.stringify(Object.assign({}, ok, { mode: "real", activeDir: "" })))
    return M.canAutoHandoff(r, ["/home/u/work"], "/home/u") === false
  })()],
  ["parses handoff log JSON and skips invalid rows", (() => {
    const rows = M.parseLog(JSON.stringify([
      { at: "2026-12-08T14:22:06Z", from: "claude", to: "opencode", dir: "/tmp/p", file: "/tmp/p/.relay/handoff-1.md", via: "t3" },
      { at: "x", from: "../bad", to: "opencode" },
      "junk"
    ]))
    return rows.length === 1 && rows[0].via === "t3" && rows[0].from === "claude"
  })()],
  ["parses widget settings from shell.json", (() => {
    const raw = JSON.stringify({
      bar: { layout: { right: [
        { id: "other" },
        { id: "usv.agent-relay", threshold: 85, refreshSec: 15, activeWindowMin: 360, via: "desktop", memory: "cachly", handoffMaxAgeDays: 7, autoHandoff: true, autoHandoffDirs: ["~/work", "/bad/../x"], mock: true }
      ] } }
    })
    const c = M.parseWidgetSettings(raw, "usv.agent-relay")
    return c.threshold === 85 && c.refreshSec === 15 && c.activeWindowMin === 360
      && c.via === "desktop" && c.memory === "cachly"
      && c.handoffMaxAgeDays === 7 && c.autoHandoff === true
      && c.autoHandoffDirs.length === 1 && c.autoHandoffDirs[0] === "~/work" && c.mock === true
  })()],
  ["autoHandoff honors private status.approvedDirs without shell.json list", (() => {
    const r = M.parseStatus(JSON.stringify(Object.assign({}, ok, { mode: "real", activeDir: "/home/u/priv", approvedDirs: ["/home/u/priv"] })))
    return M.canAutoHandoff(r, [], "/home/u") === true
  })()],
  ["minutesSince computes elapsed minutes", M.minutesSince("2026-12-08T15:00:00Z", Date.parse("2026-12-08T15:45:00Z")) === 45]
]

let failed = 0
for (const [name, pass] of cases) {
  if (!pass) failed++
  console.log((pass ? "ok   " : "FAIL ") + name)
}
console.log(failed ? `${failed} failed` : `all ${cases.length} passed`)
process.exit(failed ? 1 : 0)
