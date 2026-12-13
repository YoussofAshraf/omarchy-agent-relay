#!/bin/bash
# Run: bash tests/cli.test.sh
# Exercises bin/agent-relay with the two fake agents only: no model is called,
# no real agent is launched, and nothing outside a temporary directory changes.

set -uo pipefail

CLI="$(cd "$(dirname "$0")/.." && pwd)/bin/agent-relay"
export AGENT_RELAY_STATE=$(mktemp -d)
export AGENT_RELAY_NO_WAIT=1
trap 'rm -rf "$AGENT_RELAY_STATE"' EXIT
REPO="$AGENT_RELAY_STATE/mock/repo"
# The opencode and pi readers only ever see fixtures built below.
FIX="$AGENT_RELAY_STATE/fixtures"
export AGENT_RELAY_OPENCODE_DB="$FIX/opencode.db"
export AGENT_RELAY_PI_SESSIONS="$FIX/pi"

failed=0 total=0
check() {
  total=$((total + 1))
  if eval "$2" >/dev/null 2>&1; then echo "ok   $1"; else echo "FAIL $1"; failed=$((failed + 1)); fi
}

relay() { "$CLI" --mock "$@"; }

"$CLI" mock setup >/dev/null
check "setup makes two fake agents" '[[ $(relay status --json | jq -r "[.agents[].id] | join(\",\")") == mock-alpha,mock-beta ]]'
check "alpha starts as current" '[[ $(relay status --json | jq -r .current) == mock-alpha ]]'
check "no alert at 40%" '[[ $(relay status --json | jq -r .alert) == false ]]'
check "beta is the suggested next agent" '[[ $(relay pick) == mock-beta ]]'

"$CLI" mock set mock-alpha 95 >/dev/null
check "alert at 95%" '[[ $(relay status --json | jq -r .alert) == true ]]'
check "percent is the highest limit" '[[ $(relay status --json | jq -r ".agents[0].percent") == 95 ]]'
check "threshold option moves the line" '[[ $("$CLI" --mock --threshold 96 status --json | jq -r .alert) == false ]]'

out=$(relay handoff --no-launch 2>/dev/null)
check "handoff prints the file it wrote" '[[ -f $out && $out == $REPO/.relay/handoff-*.md ]]'
check "handoff.md points at it" '[[ $(readlink "$REPO/.relay/handoff.md") == $(basename "$out") ]]'
check "directory comes from the transcript" 'grep -q "Mock Alpha → Mock Beta" "$REPO/.relay/handoff.md"'
check "includes the user request" 'grep -q "Add a /health endpoint" "$REPO/.relay/handoff.md"'
check "includes the agent next step" 'grep -q "Next: create tests/test_health.py" "$REPO/.relay/handoff.md"'
check "lists edited files" 'grep -q "app.py\`" "$REPO/.relay/handoff.md"'
check "includes git state" 'grep -q " M app.py" "$REPO/.relay/handoff.md"'
check "redacts secrets" '! grep -q "sk-mock1234567890" "$REPO/.relay/handoff.md" && grep -q "\[redacted-key\]" "$REPO/.relay/handoff.md"'
check "handoff file is private" '[[ $(stat -c %a "$out") == 600 ]]'
check ".relay is git-ignored" '[[ -z $(git -C "$REPO" status --short .relay) ]]'
check "handoff is logged" '[[ $(relay status --json | jq -r .lastHandoff.to) == mock-beta ]]'

relay mock agent mock-beta "$REPO" "Read .relay/handoff.md" >/dev/null
check "fake agent leaves a trace" '[[ -f $REPO/.relay/continued-by-mock-beta.txt ]]'
check "fake agent becomes current" '[[ $(relay status --json | jq -r .current) == mock-beta ]]'
check "beta has no alert" '[[ $(relay status --json | jq -r .alert) == false ]]'

"$CLI" mock set mock-beta 97 >/dev/null
check "nobody left to take over" '[[ -z $(relay pick) ]]'
check "handoff refuses with nobody left" '! relay handoff --no-launch'
check "explicit --to an over agent still works" 'relay handoff --no-launch --to mock-alpha'
check "cannot hand off to itself" '! relay handoff --no-launch --to mock-beta'
check "rejects an unsafe agent id" '! relay handoff --no-launch --to "../x"'
check "rejects an uninstalled agent" '! relay handoff --no-launch --to codex'

# A workspace must not be able to point .relay, or the files in it, elsewhere.
LINKED="$AGENT_RELAY_STATE/linked" VICTIM="$AGENT_RELAY_STATE/victim"
mkdir -p "$LINKED" "$VICTIM"; chmod 755 "$VICTIM"; echo keep >"$VICTIM/keep.txt"
ln -s "$VICTIM" "$LINKED/.relay"
check "refuses a .relay symlink" '! relay handoff --no-launch --to mock-alpha --dir "$LINKED"'
check "symlink target keeps its mode" '[[ $(stat -c %a "$VICTIM") == 755 ]]'
check "nothing is written through the symlink" '[[ $(ls "$VICTIM") == keep.txt ]]'
rm "$LINKED/.relay"; echo x >"$LINKED/.relay"
check "refuses a .relay that is a file" '! relay handoff --no-launch --to mock-alpha --dir "$LINKED"'
rm "$LINKED/.relay"; mkdir -m 755 "$LINKED/.relay"
ln -s "$VICTIM/keep.txt" "$LINKED/.relay/handoff.md"
out=$(relay handoff --no-launch --to mock-alpha --dir "$LINKED" 2>/dev/null)
check "tightens an existing .relay to 700" '[[ $(stat -c %a "$LINKED/.relay") == 700 ]]'
check "replaces a planted handoff.md link" '[[ $(readlink "$LINKED/.relay/handoff.md") == $(basename "$out") ]]'
check "planted link target is untouched" '[[ $(cat "$VICTIM/keep.txt") == keep ]]'
check "new handoff is private" '[[ $(stat -c %a "$out") == 600 ]]'
mkdir -p "$AGENT_RELAY_STATE/real2"
check "mock agent refuses a .relay symlink" 'ln -s "$VICTIM" "$AGENT_RELAY_STATE/real2/.relay" && ! relay mock agent mock-alpha "$AGENT_RELAY_STATE/real2" x && [[ $(ls "$VICTIM") == keep.txt ]]'
mkdir -p "$AGENT_RELAY_STATE/real3/.relay"; ln -s "$VICTIM/keep.txt" "$AGENT_RELAY_STATE/real3/.relay/continued-by-mock-beta.txt"
relay mock agent mock-beta "$AGENT_RELAY_STATE/real3" x >/dev/null 2>&1
check "mock marker replaces a planted link" '[[ ! -L $AGENT_RELAY_STATE/real3/.relay/continued-by-mock-beta.txt ]] && grep -q "Continued by mock-beta" "$AGENT_RELAY_STATE/real3/.relay/continued-by-mock-beta.txt"'
check "planted marker target is untouched" '[[ $(cat "$VICTIM/keep.txt") == keep ]]'
check "rejects a bad threshold" '! "$CLI" --threshold 0 status'
check "rejects a bad mock percent" '! "$CLI" mock set mock-alpha 300'
check "--dir overrides the transcript" 'd=$(mktemp -d) && relay handoff --no-launch --to mock-alpha --dir "$d" && [[ -f $d/.relay/handoff.md ]] && rm -rf "$d"'
check "another project's session is not used" 'd=$(mktemp -d) && relay handoff --no-launch --from mock-alpha --to mock-beta --dir "$d" && ! grep -q "health endpoint" "$d/.relay/handoff.md" && grep -q "No Mock Alpha session" "$d/.relay/handoff.md" && rm -rf "$d"'
check "a non-git directory still works" 'd=$(mktemp -d) && relay handoff --no-launch --to mock-alpha --dir "$d" && grep -q "Not a git repository" "$d/.relay/handoff.md" && rm -rf "$d"'

# ---------- Claude Code: compaction summaries are not messages ----------

jq -nc --arg cwd "$REPO" '{type: "user", isCompactSummary: true, cwd: $cwd,
  message: {role: "user", content: "This session is being continued. SUMMARY-MARK"}}' \
  >>"$AGENT_RELAY_STATE/mock/sessions/mock-alpha/session.jsonl"
check "a compaction summary is skipped" 'out=$(relay transcript --from mock-alpha) && grep -q "Add a /health endpoint" <<<"$out" && ! grep -q SUMMARY-MARK <<<"$out"'

# ---------- opencode (SQLite) ----------

mkdir -p "$FIX/proj" "$FIX/other" "$FIX/it's here" "$FIX/pi"
PROJ=$(cd "$FIX/proj" && pwd -P)
OTHER=$(cd "$FIX/other" && pwd -P)
QUOTED=$(cd "$FIX/it's here" && pwd -P)
q() { printf "'%s'" "${1//\'/\'\'}"; }
msg() { jq -nc "$@"; }

# opencode 2 layout: sessions in session_v2, assistant parts either inline in
# the message content or in session_part.
sqlite3 "$AGENT_RELAY_OPENCODE_DB" <<SQL
create table session_v2 (id text primary key, parent_id text, directory text not null,
  time_updated integer not null, time_archived integer);
create table session_message (id text primary key, session_id text not null, type text not null,
  seq integer not null, data text not null);
create table session_part (message_id text not null, session_id text not null, ordinal integer not null,
  type text not null, data text not null);
insert into session_v2 values ('ses_main', null, $(q "$PROJ"), 2000, null);
insert into session_v2 values ('ses_child', 'ses_main', $(q "$PROJ"), 9000, null);
insert into session_v2 values ('ses_archived', null, $(q "$PROJ"), 9500, 9600);
insert into session_v2 values ('ses_other', null, $(q "$OTHER"), 3000, null);
insert into session_v2 values ('ses_quote', null, $(q "$QUOTED"), 1000, null);
insert into session_message values ('m1', 'ses_main', 'user', 1, $(q "$(msg '{text: "Port the CLI to Go and keep the flags the same."}')"));
insert into session_message values ('m2', 'ses_main', 'assistant', 2, $(q "$(msg --arg f "$PROJ/main.go" '{content: [
  {type: "reasoning", text: "PRIVATE-REASONING"},
  {type: "text", text: "Starting with main.go."},
  {type: "tool", name: "write", state: {input: {path: $f}}},
  {type: "tool", name: "read", state: {input: {path: "/etc/READ-ONLY-FILE"}}}]}')"));
insert into session_message values ('m3', 'ses_main', 'synthetic', 3, $(q "$(msg '{text: "SYNTHETIC-MARK"}')"));
insert into session_message values ('m4', 'ses_main', 'assistant', 4, $(q "$(msg '{content: []}')"));
insert into session_part values ('m4', 'ses_main', 0, 'text', $(q "$(msg '{type: "text", text: "Flags are parsed. Next: port the config loader. token=supersecretvalue"}')"));
insert into session_part values ('m4', 'ses_main', 1, 'tool', $(q "$(msg --arg f "$PROJ/flags.go" '{type: "tool", name: "edit", state: {input: {path: $f}}}')"));
insert into session_message values ('c1', 'ses_child', 'user', 1, $(q "$(msg '{text: "SUBAGENT-MARK"}')"));
insert into session_message values ('a1', 'ses_archived', 'user', 1, $(q "$(msg '{text: "ARCHIVED-MARK"}')"));
insert into session_message values ('o1', 'ses_other', 'user', 1, $(q "$(msg '{text: "OTHER-PROJECT-MARK"}')"));
insert into session_message values ('q1', 'ses_quote', 'user', 1, $(q "$(msg '{text: "QUOTE-DIR-MARK"}')"));
SQL
sum_before=$(sha256sum "$AGENT_RELAY_OPENCODE_DB")

oc() { "$CLI" transcript --from opencode "$@"; }
check "opencode: reads the session for the directory" 'out=$(oc --dir "$PROJ") && grep -q "^\*\*User:\*\* Port the CLI to Go" <<<"$out"'
check "opencode: inline and part-table text, in order" 'out=$(oc --dir "$PROJ") && [[ $(grep -n "Starting with main.go" <<<"$out" | cut -d: -f1) -lt $(grep -n "Flags are parsed" <<<"$out" | cut -d: -f1) ]]'
check "opencode: edited files, not read ones" 'out=$(oc --dir "$PROJ") && grep -q "main.go" <<<"$out" && grep -q "flags.go" <<<"$out" && ! grep -q READ-ONLY-FILE <<<"$out"'
check "opencode: no reasoning or synthetic text" 'out=$(oc --dir "$PROJ") && ! grep -q -e PRIVATE-REASONING -e SYNTHETIC-MARK <<<"$out"'
check "opencode: skips subagent and archived sessions" 'out=$(oc --dir "$PROJ") && ! grep -q -e SUBAGENT-MARK -e ARCHIVED-MARK <<<"$out"'
check "opencode: another directory is not mixed in" 'out=$(oc --dir "$PROJ") && ! grep -q OTHER-PROJECT-MARK <<<"$out" && oc --dir "$OTHER" | grep -q OTHER-PROJECT-MARK'
check "opencode: a quote in the path is safe" 'oc --dir "$QUOTED" | grep -q QUOTE-DIR-MARK'
check "opencode: without --dir, the newest session and its directory" 'out=$(oc) && grep -q "^Directory: $OTHER$" <<<"$out"'
check "opencode: no session for a directory" '! oc --dir "$AGENT_RELAY_STATE"'
out=$(relay handoff --no-launch --from opencode --to mock-beta --dir "$PROJ" 2>/dev/null)
check "opencode: handoff carries the conversation" 'grep -q "Next: port the config loader" "$PROJ/.relay/handoff.md" && grep -q "## Files opencode edited" "$PROJ/.relay/handoff.md"'
check "opencode: handoff redacts secrets" '! grep -q supersecretvalue "$PROJ/.relay/handoff.md"'
check "opencode: the database is never written" '[[ $(sha256sum "$AGENT_RELAY_OPENCODE_DB") == "$sum_before" ]]'

# opencode 1 layout: no session_v2, the role inside the message data.
mv "$AGENT_RELAY_OPENCODE_DB" "$FIX/opencode2.db"
sqlite3 "$AGENT_RELAY_OPENCODE_DB" <<SQL
create table session (id text primary key, parent_id text, directory text not null,
  time_updated integer not null, time_archived integer);
create table message (id text primary key, session_id text not null, time_created integer not null, data text not null);
create table part (id text primary key, message_id text not null, session_id text not null, data text not null);
insert into session values ('ses_old', null, $(q "$PROJ"), 100, null);
insert into message values ('msg_1', 'ses_old', 1, $(q "$(msg '{role: "user"}')"));
insert into part values ('prt_1', 'msg_1', 'ses_old', $(q "$(msg '{type: "text", text: "Rename the package."}')"));
insert into part values ('prt_2', 'msg_1', 'ses_old', $(q "$(msg '{type: "text", synthetic: true, text: "SYNTHETIC-MARK"}')"));
insert into message values ('msg_2', 'ses_old', 2, $(q "$(msg '{role: "assistant"}')"));
insert into part values ('prt_3', 'msg_2', 'ses_old', $(q "$(msg '{type: "text", text: "Renamed in go.mod."}')"));
insert into part values ('prt_4', 'msg_2', 'ses_old', $(q "$(msg --arg f "$PROJ/go.mod" '{type: "tool", tool: "edit", state: {input: {filePath: $f}}}')"));
SQL
check "opencode 1: reads the older layout" 'out=$(oc --dir "$PROJ") && grep -q "Rename the package" <<<"$out" && grep -q "Renamed in go.mod" <<<"$out" && grep -q "go.mod$" <<<"$out" && ! grep -q SYNTHETIC-MARK <<<"$out"'
rm -f "$AGENT_RELAY_OPENCODE_DB"
check "opencode: no database falls back to git state" 'relay handoff --no-launch --from opencode --to mock-beta --dir "$PROJ" >/dev/null 2>&1 && grep -q "No opencode session" "$PROJ/.relay/handoff.md"'

# ---------- pi (JSONL tree) ----------

pi_dir() { local n=${1#/}; echo "$AGENT_RELAY_PI_SESSIONS/--${n//[\/\\:]/-}--"; }
mkdir -p "$(pi_dir "$PROJ")" "$(pi_dir "$OTHER")"
PI_FILE="$(pi_dir "$PROJ")/2026-12-01T10-00-00-000Z_aaaa.jsonl"
{
  jq -nc --arg cwd "$PROJ" '{type: "session", version: 3, id: "s1", timestamp: "2026-12-01T10:00:00Z", cwd: $cwd}'
  jq -nc '{type: "message", id: "e1", parentId: null, message: {role: "system", content: "SYSTEM-PROMPT-MARK"}}'
  jq -nc '{type: "message", id: "e2", parentId: "e1", message: {role: "user", content: "Add retries to the HTTP client."}}'
  jq -nc '{type: "message", id: "e3", parentId: "e2", message: {role: "assistant", content: [{type: "text", text: "ABANDONED-BRANCH-MARK"}]}}'
  jq -nc --arg f "$PROJ/client.go" '{type: "message", id: "e4", parentId: "e2", message: {role: "assistant", content: [
    {type: "thinking", thinking: "PRIVATE-THINKING"},
    {type: "text", text: "Retries are in. Next: add jitter to the backoff."},
    {type: "toolCall", id: "t1", name: "edit", arguments: {path: $f}},
    {type: "toolCall", id: "t2", name: "read", arguments: {path: "/etc/READ-ONLY-FILE"}}]}}'
  echo '{"this line is broken'
  jq -nc '{type: "message", id: "e5", parentId: "e4", message: {role: "toolResult", toolName: "edit", content: [{type: "text", text: "TOOL-RESULT-MARK"}]}}'
  jq -nc '{type: "message", id: "e6", parentId: "e5", message: {role: "user", content: [{type: "text", text: "Also log each retry."}]}}'
  jq -nc '{type: "label", id: "e7", parentId: "e6", targetId: "e2", label: "start"}'
} >"$PI_FILE"
touch -d '2026-12-01 10:00' "$PI_FILE"
# Same folder name, different directory: pi maps both "/" and "-" to "-".
jq -nc --arg cwd "$PROJ-x" '{type: "session", version: 3, id: "s2", cwd: $cwd}' >"$(pi_dir "$PROJ")/2026-12-02_bbbb.jsonl"
jq -nc '{type: "message", id: "x1", parentId: null, message: {role: "user", content: "COLLIDING-DIR-MARK"}}' >>"$(pi_dir "$PROJ")/2026-12-02_bbbb.jsonl"
touch -d '2026-12-02 10:00' "$(pi_dir "$PROJ")/2026-12-02_bbbb.jsonl"
OTHER_PI="$(pi_dir "$OTHER")/2026-12-03_cccc.jsonl"
{
  jq -nc --arg cwd "$OTHER" '{type: "session", version: 3, id: "s3", cwd: $cwd}'
  jq -nc '{type: "message", id: "o1", parentId: null, message: {role: "user", content: "OTHER-PROJECT-MARK"}}'
} >"$OTHER_PI"
touch -d '2026-12-03 10:00' "$OTHER_PI"

pi() { "$CLI" transcript --from pi "$@"; }
check "pi: reads the session for the directory" 'out=$(pi --dir "$PROJ") && grep -q "^Session: $PI_FILE$" <<<"$out" && grep -q "^\*\*User:\*\* Add retries" <<<"$out"'
check "pi: string and block content, in order" 'out=$(pi --dir "$PROJ") && [[ $(grep -n "Retries are in" <<<"$out" | cut -d: -f1) -lt $(grep -n "Also log each retry" <<<"$out" | cut -d: -f1) ]]'
check "pi: follows the current branch only" '! pi --dir "$PROJ" | grep -q ABANDONED-BRANCH-MARK'
check "pi: no system, thinking or tool output" '! pi --dir "$PROJ" | grep -q -e SYSTEM-PROMPT-MARK -e PRIVATE-THINKING -e TOOL-RESULT-MARK'
check "pi: edited files, not read ones" 'out=$(pi --dir "$PROJ") && grep -q "client.go$" <<<"$out" && ! grep -q READ-ONLY-FILE <<<"$out"'
check "pi: a session from a colliding folder name is not used" '! pi --dir "$PROJ" | grep -q COLLIDING-DIR-MARK'
check "pi: without --dir, the newest session and its directory" 'out=$(pi) && grep -q "^Directory: $OTHER$" <<<"$out"'
check "pi: handoff carries the conversation" 'relay handoff --no-launch --from pi --to mock-beta --dir "$PROJ" >/dev/null 2>&1 && grep -q "Next: add jitter" "$PROJ/.relay/handoff.md" && grep -q "## Files pi edited" "$PROJ/.relay/handoff.md"'
pi_v1="$(pi_dir "$OTHER")/2026-12-04_dddd.jsonl"
{
  jq -nc --arg cwd "$OTHER" '{type: "session", id: "s4", cwd: $cwd}'
  jq -nc '{type: "message", message: {role: "user", content: "LINEAR-SESSION-MARK"}}'
} >"$pi_v1"
touch -d '2026-12-04 10:00' "$pi_v1"
check "pi: an old session without ids is read in order" 'pi --dir "$OTHER" | grep -q LINEAR-SESSION-MARK'
# Claude Code names a project's folder by turning every non-alphanumeric
# character into "-", so /x/a-b and /x/a/b share one folder.
mkdir -p "$FIX/cl/a-b" "$FIX/cl/a/b"
CL1=$(cd "$FIX/cl/a-b" && pwd -P) CL2=$(cd "$FIX/cl/a/b" && pwd -P)
export CLAUDE_CONFIG_DIR="$FIX/claude"
CLB="$CLAUDE_CONFIG_DIR/projects/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$CL1")"
mkdir -p "$CLB"
claude_msg() { jq -nc --arg cwd "$1" --arg t "$2" '{type: "user", cwd: $cwd, message: {role: "user", content: $t}}'; }
{ claude_msg "$CL1" "FIRST-PROJECT-MARK"; claude_msg "$CL2" "CD-LATER-MARK"; } >"$CLB/one.jsonl"
claude_msg "$CL2" "COLLIDING-PROJECT-MARK" >"$CLB/two.jsonl"
touch -d '2026-12-01 10:00' "$CLB/one.jsonl"; touch -d '2026-12-02 10:00' "$CLB/two.jsonl"
cl() { "$CLI" transcript --from claude "$@"; }
check "claude: the folder name really collides" '[[ $(sed "s/[^A-Za-z0-9]/-/g" <<<"$CL1") == $(sed "s/[^A-Za-z0-9]/-/g" <<<"$CL2") ]]'
check "claude: a newer session from a colliding path is not used" 'out=$(cl --dir "$CL1") && grep -q FIRST-PROJECT-MARK <<<"$out" && ! grep -q COLLIDING-PROJECT-MARK <<<"$out"'
check "claude: the colliding path gets its own session" 'out=$(cl --dir "$CL2") && grep -q COLLIDING-PROJECT-MARK <<<"$out" && ! grep -q FIRST-PROJECT-MARK <<<"$out"'
check "claude: a session counts for the directory it started in" 'cl --dir "$CL1" | grep -q "^Directory: $CL1$"'
rm "$CLB/one.jsonl"
check "claude: no match means no transcript" '! cl --dir "$CL1"'
unset CLAUDE_CONFIG_DIR

# A project's git config and .gitattributes must not make Relay run anything.
EVIL="$FIX/evil-repo"
mkdir -p "$EVIL" && git -C "$EVIL" init -q && echo a >"$EVIL/f" && git -C "$EVIL" add f &&
  git -C "$EVIL" -c user.name=t -c user.email=t@t commit -qm init
echo 'f filter=evil diff=evil' >"$EVIL/.gitattributes"
git -C "$EVIL" config filter.evil.clean "touch $FIX/PWNED-filter; cat"
git -C "$EVIL" config diff.evil.textconv "touch $FIX/PWNED-textconv; cat"
git -C "$EVIL" config diff.external "touch $FIX/PWNED-external"
git -C "$EVIL" config core.fsmonitor "touch $FIX/PWNED-fsmonitor; false"
git -C "$EVIL" config log.showSignature true
git -C "$EVIL" config gpg.program "touch $FIX/PWNED-gpg"
echo b >>"$EVIL/f"; touch -d '1 hour ago' "$EVIL/f"
check "git: a hostile repo runs nothing" 'relay handoff --no-launch --from codex --to mock-beta --dir "$EVIL" >/dev/null 2>&1 && ! ls "$FIX"/PWNED-* 2>/dev/null | grep -q .'
check "git: its state is still reported" 'grep -q " M f" "$EVIL/.relay/handoff.md" && grep -q "1 file changed" "$EVIL/.relay/handoff.md"'

# A handoff is written only where git ignores it.
IGN="$FIX/ign-repo"
mkdir -p "$IGN" && git -C "$IGN" init -q && echo a >"$IGN/f" && git -C "$IGN" add f &&
  git -C "$IGN" -c user.name=t -c user.email=t@t commit -qm init
mkdir -m 700 "$IGN/.relay"; : >"$IGN/.relay/.gitignore"
check "ignore: an empty .relay/.gitignore is replaced" 'relay handoff --no-launch --from codex --to mock-beta --dir "$IGN" >/dev/null 2>&1 && [[ $(cat "$IGN/.relay/.gitignore") == "*" ]] && [[ -z $(git -C "$IGN" status --porcelain --untracked-files=all) ]]'
printf '!*\n' >"$IGN/.relay/.gitignore"
check "ignore: a .gitignore that un-ignores is replaced" 'relay handoff --no-launch --from codex --to mock-beta --dir "$IGN" >/dev/null 2>&1 && [[ -z $(git -C "$IGN" status --porcelain --untracked-files=all) ]]'
rm -rf "$IGN/.relay"; mkdir -m 700 "$IGN/.relay" "$IGN/.relay/.gitignore"
check "ignore: no handoff when the ignore file cannot be written" '! relay handoff --no-launch --from codex --to mock-beta --dir "$IGN" 2>/dev/null && ! ls "$IGN/.relay"/handoff-* 2>/dev/null | grep -q .'
rm -rf "$IGN/.relay"
# A git that reports the new handoff as not ignored stops it before any content.
GITSTUB="$FIX/gitstub"; mkdir -p "$GITSTUB"
printf '#!/bin/bash\nfor a; do [[ $a == check-ignore ]] && exit 1; done\nexec %q "$@"\n' "$(command -v git)" >"$GITSTUB/git"; chmod +x "$GITSTUB/git"
check "ignore: no transcript when git would not ignore it" 'out=$(PATH="$GITSTUB:$PATH" relay handoff --no-launch --from mock-alpha --to mock-beta --dir "$IGN" 2>&1); [[ $? -ne 0 ]] && grep -q "would not ignore" <<<"$out" && ! ls "$IGN/.relay"/handoff-* 2>/dev/null | grep -q .'

PRUNE="$FIX/prune"; mkdir -p "$PRUNE/.relay"; chmod 700 "$PRUNE/.relay"
for n in 01 02 03; do echo theirs >"$PRUNE/.relay/handoff-20200101-0000$n-aaaaaa.md"; done
echo keep >"$PRUNE/.relay/notes.txt"
made=()
for i in $(seq 1 12); do made+=("$(relay handoff --no-launch --from codex --to mock-beta --dir "$PRUNE" 2>/dev/null)"); done
# Swapped after Relay wrote it (new inode): no longer Relay's file, so it is kept.
cp "${made[2]}" "$PRUNE/swap.tmp" && mv -f "$PRUNE/swap.tmp" "${made[2]}"
relay handoff --no-launch --from codex --to mock-beta --dir "$PRUNE" >/dev/null 2>&1
check "retention keeps the 10 newest Relay handoffs" '[[ ! -e ${made[0]} && ! -e ${made[1]} && -f ${made[3]} && -f ${made[11]} && $(ls "$PRUNE/.relay" | grep -c "^handoff-.*\.md$") == 14 ]]'
check "retention keeps files Relay did not write" '[[ $(cat "$PRUNE"/.relay/handoff-20200101-0000{01,02,03}-aaaaaa.md | grep -c theirs) == 3 && -f $PRUNE/.relay/notes.txt && -f ${made[2]} ]]'

# The fake agent only shows a handoff file Relay wrote.
SHOWN="$FIX/shown"; mkdir -p "$SHOWN/.relay"; chmod 700 "$SHOWN/.relay"
echo PRIVATE-ELSEWHERE-MARK >"$FIX/elsewhere.md"
ln -s "$FIX/elsewhere.md" "$SHOWN/.relay/handoff.md"
check "mock agent does not show a planted handoff link" 'out=$(relay mock agent mock-beta "$SHOWN" x 2>&1) && grep -q "No handoff file found" <<<"$out" && ! grep -q PRIVATE-ELSEWHERE-MARK <<<"$out"'

check "an agent Relay cannot read says so" 'relay handoff --no-launch --from codex --to mock-beta --dir "$PROJ" >/dev/null 2>&1 && grep -q "cannot read codex" "$PROJ/.relay/handoff.md"'

# ---------- Where the next agent opens (--via) ----------
# Every program a launch could reach is a stub that only records its
# arguments, so no real agent, app or T3 thread ever starts.

STUB="$AGENT_RELAY_STATE/stubs"
CALLS="$AGENT_RELAY_STATE/calls"
mkdir -p "$STUB" "$CALLS" "$FIX/usage"
for name in t3 claude-desktop xdg-open xdg-mime omarchy-agent omarchy-default-agent; do
  cat >"$STUB/$name" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"$CALLS/$name"
case "$name \$1 \$2" in
"t3 thread list") [[ \${T3_STUB:-up} == up ]] || exit 1; cat "$FIX/t3-threads.json" ;;
"t3 thread start") echo '{"threadId":"stub"}' ;;
"xdg-mime query"*) [[ \${CLAUDE_URL_HANDLER:-} == yes ]] && echo claude.desktop ;;
esac
exit 0
EOF
  chmod +x "$STUB/$name"
done
for name in t3 claude-desktop xdg-open xdg-mime omarchy-agent; do
  [[ $(PATH="$STUB:$PATH" command -v "$name") == "$STUB/$name" ]] ||
    { echo "FAIL the $name stub does not shadow the real one; stopping before any launch"; exit 1; }
done

cat >"$FIX/t3-settings.json" <<'EOF'
{"providerInstances": {
  "claudeAgent": {"driver": "claudeAgent"},
  "work-claude": {"driver": "claudeAgent", "enabled": true},
  "codex": {"driver": "codex", "enabled": false},
  "opencode": {"driver": "opencode", "enabled": true}}}
EOF
cat >"$FIX/t3-threads.json" <<'EOF'
[{"providerInstanceId": "opencode", "model": "big-pickle", "updatedAt": "2026-12-08T20:00:00Z"},
 {"providerInstanceId": "work-claude", "model": "claude-old", "updatedAt": "2026-12-01T10:00:00Z"},
 {"providerInstanceId": "claudeAgent", "model": "claude-opus-5-5", "updatedAt": "2026-12-07T10:00:00Z"},
 {"providerInstanceId": "codex", "model": "gpt-x", "updatedAt": "2026-12-08T21:00:00Z"},
 {"providerInstanceId": "pi", "model": "pi-default", "updatedAt": "2026-12-05T10:00:00Z"}]
EOF

real() {
  PATH="$STUB:$PATH" AGENT_RELAY_USAGE_DIR="$FIX/usage" AGENT_RELAY_DEFAULT_AGENT_FILE="$FIX/no-default" \
    CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$FIX/no-claude}" \
    AGENT_RELAY_T3_SETTINGS="$FIX/t3-settings.json" "$CLI" "$@"
}

# The active agent: newest eligible activity in the last two hours (bound to its
# project directory and session), else the default with no project bound.
ACT="$FIX/active"; mkdir -p "$ACT/claude/projects/-p" "$ACT/state" "$ACT/proj-a" "$ACT/proj-b" "$ACT/private"
ACT_A=$(cd "$ACT/proj-a" && pwd -P) ACT_B=$(cd "$ACT/proj-b" && pwd -P) ACT_PRIV=$(cd "$ACT/private" && pwd -P)
echo opencode >"$ACT/default"
act_cmd() {
  PATH="$STUB:$PATH" AGENT_RELAY_USAGE_DIR="$FIX/usage" AGENT_RELAY_DEFAULT_AGENT_FILE="$ACT/default" \
    CLAUDE_CONFIG_DIR="$ACT/claude" AGENT_RELAY_OPENCODE_DB="$ACT/none.db" AGENT_RELAY_PI_SESSIONS="$ACT/none" \
    AGENT_RELAY_STATE="$ACT/state" "$CLI" "$@"
}
active() { act_cmd status --json | jq -r .current; }
check "active: no recent session means the default agent" '[[ $(active) == opencode && -z $(act_cmd status --json | jq -r .activeDir) ]]'
echo '{}' >"$ACT/claude/projects/-p/s.jsonl"
check "active: a session with no valid cwd does not count" '[[ $(active) == opencode ]]'
jq -nc --arg cwd "$ACT_A" '{type: "user", cwd: $cwd, message: {role: "user", content: "PROJ-A-MARK"}}' >"$ACT/claude/projects/-p/s.jsonl"
check "active: recent session binds agent, project and session" 'st=$(act_cmd status --json) && [[ $(jq -r .current <<<"$st") == claude && $(jq -r .activeDir <<<"$st") == "$ACT_A" && $(jq -r .activeSession <<<"$st") == "$ACT/claude/projects/-p/s.jsonl" ]]'
touch -d "3 hours ago" "$ACT/claude/projects/-p/s.jsonl"
check "active: a session older than two hours does not count" '[[ $(active) == opencode && -z $(act_cmd status --json | jq -r .activeDir) ]]'
check "active: default fallback without bound project refuses handoff without --dir" '! act_cmd handoff --no-launch --from claude --to opencode 2>/dev/null'
touch -d "10 minutes ago" "$ACT/claude/projects/-p/s.jsonl"
jq -nc --arg at "$(date -u -d "1 minute ago" +%Y-%m-%dT%H:%M:%SZ)" --arg dir "$ACT_B" '{at: $at, from: "claude", to: "agy", dir: $dir}' >"$ACT/state/handoffs.jsonl"
echo 'not json' >>"$ACT/state/handoffs.jsonl"
check "active: a newer handoff binds its target agent and project" 'st=$(act_cmd status --json) && [[ $(jq -r .current <<<"$st") == agy && $(jq -r .activeDir <<<"$st") == "$ACT_B" && -z $(jq -r .activeSession <<<"$st") ]]'
# Explicit --session binding: accepts matching session, rejects other projects or paths outside session store.
jq -nc --arg cwd "$ACT_PRIV" '{type: "user", cwd: $cwd, message: {role: "user", content: "PRIVATE-PROJ-MARK"}}' >"$ACT/claude/projects/-p/priv.jsonl"
check "session: bound --dir and --session uses that exact session" 'act_cmd handoff --no-launch --from claude --to opencode --dir "$ACT_A" --session "$ACT/claude/projects/-p/s.jsonl" >/dev/null 2>&1 && grep -q PROJ-A-MARK "$ACT_A/.relay/handoff.md" && ! grep -q PRIVATE-PROJ-MARK "$ACT_A/.relay/handoff.md"'
check "session: rejects a session belonging to another project" '! act_cmd handoff --no-launch --from claude --to opencode --dir "$ACT_A" --session "$ACT/claude/projects/-p/priv.jsonl" 2>/dev/null'
check "session: requires --dir" '! act_cmd handoff --no-launch --from claude --to opencode --session "$ACT/claude/projects/-p/s.jsonl" 2>/dev/null'
cp "$ACT/claude/projects/-p/s.jsonl" "$ACT/outside.jsonl"
check "session: rejects a file outside the agent session root" '! act_cmd handoff --no-launch --from claude --to opencode --dir "$ACT_A" --session "$ACT/outside.jsonl" 2>/dev/null'
ln -s "$ACT/claude/projects/-p/s.jsonl" "$ACT/claude/projects/-p/link.jsonl"
check "session: rejects a symlinked session file" '! act_cmd handoff --no-launch --from claude --to opencode --dir "$ACT_A" --session "$ACT/claude/projects/-p/link.jsonl" 2>/dev/null'
# Opaque context handle: status emits 24-hex handle in private 700/600 store,
# never passes private paths in jq argv, and handoff/clean accept --context and stdin.
rm -f "$ACT/claude/projects/-p/priv.jsonl"
touch "$ACT/claude/projects/-p/s.jsonl"
JQWRAP="$FIX/jqwrap"; mkdir -p "$JQWRAP"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >>"%s/jq-args"\nexec %q "$@"\n' "$FIX" "$(command -v jq)" >"$JQWRAP/jq"; chmod +x "$JQWRAP/jq"
rm -f "$FIX/jq-args"
st_ctx=$(PATH="$JQWRAP:$STUB:$PATH" AGENT_RELAY_USAGE_DIR="$FIX/usage" AGENT_RELAY_DEFAULT_AGENT_FILE="$ACT/default" \
  CLAUDE_CONFIG_DIR="$ACT/claude" AGENT_RELAY_OPENCODE_DB="$ACT/none.db" AGENT_RELAY_PI_SESSIONS="$ACT/none" \
  AGENT_RELAY_STATE="$ACT/state" "$CLI" status --json)
ctx_id=$(jq -r .contextId <<<"$st_ctx")
check "context: status emits a 24-hex opaque handle" '[[ $ctx_id =~ ^[0-9a-f]{24}$ && $(stat -c %a "$ACT/state/contexts") == 700 && $(stat -c %a "$ACT/state/contexts/$ctx_id.json") == 600 ]]'
check "context: status polling never passes private paths or session refs in jq argv" '! grep -qF "$ACT_A" "$FIX/jq-args" && ! grep -qF "$ACT_B" "$FIX/jq-args" && ! grep -qF "projects/-p/s.jsonl" "$FIX/jq-args"'
check "context: handoff --context with --note-stdin works without --dir or --session" 'printf "STDIN-NOTE-MARK sk-mock1234567890abcdefghij\n" | act_cmd handoff --no-launch --context "$ctx_id" --to opencode --note-stdin >/dev/null 2>&1 && grep -q PROJ-A-MARK "$ACT_A/.relay/handoff.md" && grep -q STDIN-NOTE-MARK "$ACT_A/.relay/handoff.md" && ! grep -q "sk-mock1234567890" "$ACT_A/.relay/handoff.md"'
check "context: rejects unknown handle or mismatched agent" '! act_cmd handoff --no-launch --context 000000000000000000000000 --to opencode 2>/dev/null && ! act_cmd handoff --no-launch --context "$ctx_id" --from opencode --to claude 2>/dev/null && ! act_cmd handoff --no-launch --context "$ctx_id" --dir "$ACT_A" --to opencode 2>/dev/null'
check "context: clean --context removes Relay handoffs without passing path" 'out=$(act_cmd clean --context "$ctx_id") && grep -q "^Removed " <<<"$out" && [[ ! -L $ACT_A/.relay/handoff.md ]]'
check "context: clean --dir-stdin reads directory from stdin" 'act_cmd handoff --no-launch --context "$ctx_id" --to opencode >/dev/null 2>&1 && out=$(printf "%s\n" "$ACT_A" | act_cmd clean --dir-stdin) && [[ $out == "Removed 1 handoff." ]]'
# Private approved-dirs store (0600 file, zero paths in jq argv) & --active-window
rm -f "$FIX/jq-args"
out=$(PATH="$JQWRAP:$STUB:$PATH" AGENT_RELAY_USAGE_DIR="$FIX/usage" AGENT_RELAY_DEFAULT_AGENT_FILE="$ACT/default" \
  CLAUDE_CONFIG_DIR="$ACT/claude" AGENT_RELAY_OPENCODE_DB="$ACT/none.db" AGENT_RELAY_PI_SESSIONS="$ACT/none" \
  AGENT_RELAY_STATE="$ACT/state" "$CLI" approve --toggle --context "$ctx_id")
check "approve: stores approved project privately with no paths in jq argv" '[[ $out == "Approved project." && $(stat -c %a "$ACT/state/approved-dirs.json") == 600 && $(act_cmd status --json | jq -r ".approvedDirs[0]") == "$ACT_A" ]] && ! grep -qF "$ACT_A" "$FIX/jq-args"'
rm -f "$FIX/jq-args"
out=$(printf '%s\n' "$ACT_A" | PATH="$JQWRAP:$STUB:$PATH" AGENT_RELAY_USAGE_DIR="$FIX/usage" AGENT_RELAY_DEFAULT_AGENT_FILE="$ACT/default" \
  CLAUDE_CONFIG_DIR="$ACT/claude" AGENT_RELAY_OPENCODE_DB="$ACT/none.db" AGENT_RELAY_PI_SESSIONS="$ACT/none" \
  AGENT_RELAY_STATE="$ACT/state" "$CLI" approve --remove-stdin)
check "approve: --remove-stdin removes project with no paths in jq argv" '[[ $out == "Removed approval." && $(act_cmd status --json | jq -r ".approvedDirs | length") == 0 ]] && ! grep -qF "$ACT_A" "$FIX/jq-args"'
touch -d "3 hours ago" "$ACT/claude/projects/-p/s.jsonl"
rm -f "$ACT/state/handoffs.jsonl"
check "active-window: extends recency window when configured" '[[ $(act_cmd status --json | jq -r .current) == opencode && $(act_cmd --active-window 240 status --json | jq -r .current) == claude ]]'
check "active-window: rejects out-of-range values" '! "$CLI" --active-window 2 status && ! "$CLI" --active-window 9999 status'
# Waits for a stub to be called, since launches run in the background.
called() { local i; for i in $(seq 40); do [[ -s $CALLS/$1 ]] && return 0; sleep 0.05; done; return 1; }
# Waits a moment, then makes sure a stub was never called.
not_called() { sleep 0.3; [[ ! -e $CALLS/$1 ]]; }
fresh() { rm -f "$CALLS"/*; }
# Hands off from opencode in the fixture project; prints where it opened.
via() {
  fresh
  local g=()
  if [[ $1 == --via ]]; then g=(--via "$2"); shift 2; fi
  real "${g[@]}" handoff --from opencode --dir "$PROJ" "$@" 2>&1 >/dev/null | tail -n1
}

out=$(via --via t3 --to claude)
check "t3: opens in T3 Code when it knows the project" '[[ $out == "opened: t3" ]]'
check "t3: newest thread of that agent picks provider and model" 'called t3 && grep -q -- "--provider claudeAgent --model claude-opus-5-5" "$CALLS/t3"'
check "t3: the thread runs in the project with the handoff prompt" 'grep -q "^thread start \. Read .relay/handoff.md" "$CALLS/t3"'
check "t3: no other launcher runs" 'not_called claude-desktop && not_called omarchy-agent'
check "t3: is the default" '[[ $(via --to claude) == "opened: t3" ]]'
check "t3: the log says where it opened" '[[ $(jq -r .via <<<"$(tail -n1 "$AGENT_RELAY_STATE/handoffs.jsonl")") == t3 ]]'

out=$(T3_STUB=down via --to claude)
check "desktop: T3 not running falls back to the desktop app" '[[ $out == "opened: desktop" ]] && ! grep -q "thread start" "$CALLS/t3"'
check "desktop: Claude opens a new session with the prompt and folder" 'called claude-desktop && grep -q "^claude://code/new?q=Read%20.relay%2Fhandoff.md" "$CALLS/claude-desktop" && grep -qF "folder=$(jq -rn --arg s "$PROJ" "\$s|@uri")" "$CALLS/claude-desktop"'
check "desktop: no terminal as well" 'not_called omarchy-agent'

out=$(via --to codex)
check "t3: a switched-off provider is not used" '[[ $out == "opened: terminal" ]] && ! grep -q "thread start" "$CALLS/t3"'
check "terminal: falls back to the agent CLI" 'called omarchy-agent && grep -q "^--agent codex --prompt Read .relay/handoff.md" "$CALLS/omarchy-agent"'

out=$(via --to pi)
check "t3: pi opens in T3 Code through its pi driver" '[[ $out == "opened: t3" ]] && grep -q -- "--provider pi --model pi-default" "$CALLS/t3"'

out=$(via --to hermes)
check "t3: an agent T3 has no thread for falls back to the CLI" '[[ $out == "opened: terminal" ]] && ! grep -q "thread start" "$CALLS/t3" && called omarchy-agent && grep -q "^--agent hermes " "$CALLS/omarchy-agent"'

out=$(via --via desktop --to claude)
check "desktop: --via desktop skips T3 Code" '[[ $out == "opened: desktop" ]] && not_called t3'

out=$(via --via terminal --to claude)
check "terminal: --via terminal only opens the CLI" '[[ $out == "opened: terminal" ]] && called omarchy-agent && not_called t3 && not_called claude-desktop'

check "rejects an unknown --via" '! real --via browser status'
check "--no-launch opens nothing" 'fresh; real handoff --no-launch --from opencode --to claude --dir "$PROJ" && not_called t3 && not_called claude-desktop && not_called omarchy-agent'

check "claude: handoff omits a colliding transcript" 'fresh; CLAUDE_CONFIG_DIR="$FIX/claude" real handoff --no-launch --from claude --to opencode --dir "$CL1" >/dev/null 2>&1 && ! grep -q COLLIDING-PROJECT-MARK "$CL1/.relay/handoff.md" && grep -q "No claude session" "$CL1/.relay/handoff.md"'

# ---------- Optional MCP memory hint (--memory) ----------

MEMDIR="$FIX/memdir"; mkdir -p "$MEMDIR"
relay handoff --no-launch --from codex --to mock-beta --dir "$MEMDIR" >/dev/null 2>&1
check "memory: off by default" '! grep -q "MCP server" "$MEMDIR/.relay/handoff.md"'
relay --memory cachly handoff --no-launch --from codex --to mock-beta --dir "$MEMDIR" >/dev/null 2>&1
check "memory: cachly adds session_start guidance" 'grep -q "cachly" "$MEMDIR/.relay/handoff.md" && grep -q "session_start\` with focus set to this task" "$MEMDIR/.relay/handoff.md"'
check "memory: cachly lists all four steps" 'grep -q "learn_from_attempts" "$MEMDIR/.relay/handoff.md" && grep -q "smart_recall" "$MEMDIR/.relay/handoff.md" && grep -q "session_end" "$MEMDIR/.relay/handoff.md"'
relay handoff --no-launch --from codex --to mock-beta --dir "$MEMDIR" --memory mem0 >/dev/null 2>&1
check "memory: generic MCP name works on handoff" 'grep -q "mem0" "$MEMDIR/.relay/handoff.md" && ! grep -q "session_start" "$MEMDIR/.relay/handoff.md"'
check "memory: rejects unsafe names" '! "$CLI" --memory "../evil" status && ! "$CLI" --memory "a b" status && ! "$CLI" --memory "-flag" status'
fresh
real --memory cachly handoff --from opencode --to claude --dir "$PROJ" >/dev/null 2>&1
check "memory: launch prompt mentions cachly session_start" 'called t3 && grep -q "call session_start with this task as focus" "$CALLS/t3" && grep -q "cachly steps at the end of .relay/handoff.md" "$CALLS/t3"'

# ---------- Optional age pruning (--max-age) and manual clean ----------

CLEAN="$FIX/clean"; mkdir -p "$CLEAN/.relay"; chmod 700 "$CLEAN/.relay"
echo theirs >"$CLEAN/.relay/handoff-20200101-000001-aaaaaa.md"
touch -d "30 days ago" "$CLEAN/.relay/handoff-20200101-000001-aaaaaa.md"
echo keep >"$CLEAN/.relay/notes.txt"
c_old=$(relay handoff --no-launch --from codex --to mock-beta --dir "$CLEAN" 2>/dev/null)
c_swap=$(relay handoff --no-launch --from codex --to mock-beta --dir "$CLEAN" 2>/dev/null)
c_new=$(relay handoff --no-launch --from codex --to mock-beta --dir "$CLEAN" 2>/dev/null)
cp "$c_swap" "$CLEAN/swap.tmp" && mv -f "$CLEAN/swap.tmp" "$c_swap"
touch -d "10 days ago" "$c_old" "$c_swap"
touch -d "2 days ago" "$c_new"
c_latest=$(relay --max-age 7 handoff --no-launch --from codex --to mock-beta --dir "$CLEAN" 2>/dev/null)
check "max-age: prunes old Relay handoff and keeps recent + non-Relay" '[[ ! -e $c_old && -f $c_new && -f $c_latest && -f $c_swap && -f $CLEAN/.relay/handoff-20200101-000001-aaaaaa.md && -f $CLEAN/.relay/notes.txt ]]'
check "max-age: rejects invalid values" '! "$CLI" --max-age -1 status && ! "$CLI" --max-age 9999 status && ! "$CLI" --max-age abc status'

touch -d "10 days ago" "$c_new"
check "clean --older-than removes only old Relay handoffs" 'out=$(relay clean --dir "$CLEAN" --older-than 7) && [[ $out == "Removed 1 handoff." && ! -e $c_new && -f $c_latest && -L $CLEAN/.relay/handoff.md && -f $c_swap ]]'
check "clean removes remaining Relay handoffs and dangling link" 'out=$(relay clean --dir "$CLEAN") && [[ $out == "Removed 1 handoff." && ! -e $c_latest && ! -L $CLEAN/.relay/handoff.md && -f $c_swap && -f $CLEAN/.relay/handoff-20200101-000001-aaaaaa.md && -f $CLEAN/.relay/notes.txt ]]'
check "clean with nothing left reports nothing" '[[ $(relay clean --dir "$CLEAN") == "Nothing to clean." ]]'
NOCLEAN="$FIX/noclean"; mkdir -p "$NOCLEAN"
check "clean without .relay succeeds and creates nothing" '[[ $(relay clean --dir "$NOCLEAN") == "Nothing to clean." && ! -e $NOCLEAN/.relay ]]'
ln -s "$VICTIM/keep.txt" "$CLEAN/.relay/handoff.md"
check "clean leaves a planted handoff.md link alone" 'relay clean --dir "$CLEAN" >/dev/null && [[ -L $CLEAN/.relay/handoff.md && $(cat "$VICTIM/keep.txt") == keep ]]'
SYMCLEAN="$FIX/symclean"; mkdir -p "$SYMCLEAN"; ln -s "$VICTIM" "$SYMCLEAN/.relay"
check "clean refuses a .relay symlink" '! relay clean --dir "$SYMCLEAN" && [[ $(cat "$VICTIM/keep.txt") == keep ]]'
check "log --json returns newest handoffs as valid JSON" 'out=$(relay log --json 5) && jq -e "type == \"array\" and length >= 1 and (.[0].to | type) == \"string\"" <<<"$out"'

"$CLI" mock clean >/dev/null
check "clean removes mock state" '[[ ! -d $AGENT_RELAY_STATE/mock ]]'

echo
((failed)) && echo "$failed of $total failed" || echo "all $total passed"
exit $((failed > 0))
