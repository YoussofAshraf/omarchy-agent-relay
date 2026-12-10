# Agent Relay

![Agent Relay](preview.png)

An Omarchy shell plugin. When the coding agent you use nears its usage limit,
the bar icon turns red, and you can hand the task to another agent. The next
agent starts with a written handoff, so you don't have to explain the work again.

Click the bar icon for the quick popup, or right-click it (or click **Dashboard**
in the popup) to open the responsive Hyprland dashboard window with live usage,
bound project/session details, an optional handoff note, history, cleanup, and
all settings.

The active agent is the one you used most recently in the last two hours: the
newest eligible Claude Code, opencode or pi session (bound to its project
directory and session), or the agent and project directory the last handoff
went to. With no recent activity it is Omarchy's default agent with no project
bound, so a handoff must specify `--dir`.

## What a handoff contains

`.relay/handoff.md` in the project folder, with:

- the last messages of the agent's session in that directory
- the files it edited
- the git branch, status and diff stat
- a "continue from here" task

Secrets that look like API keys or tokens are redacted on a best-effort basis.
`.relay/` is a private folder (`0700`) holding the handoff (`0600`) and a
`.gitignore` that keeps it out of git. Relay checks that git really ignores the
new file before writing anything into it, and stops otherwise. Relay keeps the
10 newest handoffs it wrote (and optionally removes ones older than
`handoffMaxAgeDays`) and deletes only files it wrote itself: files
listed in its log that still have the same inode. You can also run
`bin/agent-relay clean` once a task is done. Any other file in `.relay/`,
including a `handoff-*.md` you put there or edited by replacing it, is left
alone.

Sessions are read for **Claude Code** (`~/.claude/projects/`), **opencode**
(`~/.local/share/opencode/opencode.db`, opened read-only) and **pi**
(`~/.pi/agent/sessions/`). For any other agent, or when no session exists for
the directory, the handoff is written from the git state alone. A session is
used only when the directory it recorded is the project folder itself.

Agent Relay itself never calls a model or an API. Opening the next agent
does: through T3 Code or the terminal it starts that agent's run, which uses
that agent's quota. The desktop app waits for you to press send. Use
`--no-launch` (or leave `autoHandoff` off, the default) to only write the file.

## Where the next agent opens

The `via` setting picks the first place to try. Each one falls back to the next:

1. **T3 Code** (`t3`): starts a thread in the project with `t3 thread start`.
   T3 must be running and know the directory as a project. The thread reuses the
   provider and model of the newest thread on the same agent. Providers that are
   switched off in T3 are skipped.
2. **Desktop app** (`desktop`): Claude's app opens a new Claude Code session with
   the prompt filled in and the folder attached. You press send.
3. **Terminal** (`terminal`): `omarchy-agent --agent <id> --prompt …`. This is
   always the last fallback.

## Install

```bash
omarchy plugin add https://github.com/YoussofAshraf/omarchy-agent-relay.git --enable
omarchy bar put io.github.youssofashraf.agent-relay --section right
```

To check a clone before installing, run `omarchy plugin validate .` in it.

## Remove

```bash
omarchy plugin remove io.github.youssofashraf.agent-relay
rm -rf ~/.local/state/agent-relay   # optional: handoff log and mock state
```

`omarchy plugin remove` disables the plugin and deletes its folder. Handoff
files stay in the project folders where they were written. Delete a project's
`.relay/` folder to remove them.

## Settings

| Setting | Default |
|---|---|
| `mock` | `false`. Two fake agents, `mock-alpha` and `mock-beta`, that spend no tokens |
| `threshold` | `90`. Percent of the agent's highest limit |
| `order` | `"claude codex opencode pi"`. Agents to prefer as the next one |
| `refreshSec` | `30`. How often to re-read usage and active sessions (`5`–`600` seconds) |
| `activeWindowMin` | `120`. How long a recent session counts as the active agent (`5`–`1440` minutes) |
| `autoHandoff` | `false`. Hand off automatically for approved projects (stored privately in `~/.local/state/agent-relay/approved-dirs.json` via Dashboard or `bin/agent-relay approve`, or optionally `autoHandoffDirs`) instead of notifying; unlisted projects still ask for confirmation |
| `autoHandoffDirs` | `[]`. Optional extra project directories approved for `autoHandoff` (Dashboard stores approvals privately in `0600` state instead of `shell.json`) |
| `via` | `"t3"`. `"t3"`, `"desktop"` or `"terminal"` |
| `memory` | `""` (off). Optional MCP memory server name (e.g. `"cachly"`) to reference in handoffs so the next agent also loads prior session lessons |
| `handoffMaxAgeDays` | `0` (off). Optional age limit in days (`1`–`3650`) for Relay handoffs, in addition to the 10-handoff cap |

Change one with `omarchy bar set io.github.youssofashraf.agent-relay <setting> <value> --json`.

## Command line

The plugin runs `bin/agent-relay`, which you can also use from a terminal:

```bash
bin/agent-relay status                 # each agent's usage and the next one
bin/agent-relay handoff --no-launch    # write the handoff only
bin/agent-relay handoff --to pi        # hand off to a specific agent
bin/agent-relay handoff --memory cachly # also ask the next agent to load cachly MCP lessons
bin/agent-relay --via terminal handoff # skip T3 Code and the desktop app
bin/agent-relay clean --dir .          # remove Relay handoffs once a task is done
bin/agent-relay clean --dir . --older-than 7
bin/agent-relay log                    # past handoffs
bin/agent-relay transcript --from opencode --dir .
```

## Try it without spending tokens

Mock mode uses two fake agents and launches nothing real:

```bash
bin/agent-relay mock setup
bin/agent-relay mock set mock-alpha 95
bin/agent-relay --mock handoff
bin/agent-relay mock clean
```

In the panel, set `mock` to `true`, then use **Alpha → 95%** and **Hand off to Mock Beta**.

## Dependencies

- Required: `bash`, `jq`, `git` 2.40 or newer, and GNU `coreutils`, `findutils`, `sed`, `gawk` (usually already installed on Omarchy).
- Optional, for opencode sessions: `sqlite3`. Without it, opencode handoffs use the git state alone.
- Optional, for T3 Code: the `t3` command.
- Optional, for the desktop app: `claude-desktop` or an `xdg-open` handler for `claude://`.
- Optional, for the terminal fallback and notifications: `omarchy-agent`, `omarchy-notification-send`, `omarchy-default-agent`.

## Safety

- Relay writes only inside the project's `.relay/` folder (and its own state in
  `~/.local/state/agent-relay`). It refuses a `.relay` that is a symlink or not
  yours, creates the handoff exclusively, and replaces `handoff.md` with a rename,
  so links planted in a project cannot redirect a write.
- git runs read-only with the project's attributes ignored and fsmonitor,
  hooks, external diff, textconv and signature checks switched off, so a
  project's git config cannot make Relay run a command.
- Real launches pass the prompt as a single argument; nothing is run through a shell.
- Status polling, UI actions, and notifications never put private project paths
  or session references in process arguments: Relay binds them under an opaque
  24-hex handle in a private (`0700`/`0600`) folder under
  `~/.local/state/agent-relay/` and passes sensitive values through stdin.

## Notes

- Usage numbers come from Omarchy's Agents panel records
  (`~/.local/state/omarchy/agents/usage/`), so they are only as fresh as those.
- The plugin changes no configuration on its own. Settings change only when you change them.

## Agent Skill

`skills/agent-relay/SKILL.md` teaches compatible coding agents (Claude Code,
Codex, OpenCode, pi, Antigravity) how to check quota with `agent-relay status`,
resume from `.relay/handoff.md`, and clean up with `agent-relay clean`. Copy or
symlink `skills/agent-relay` into your agent's skills directory (for example
`~/.agents/skills/agent-relay`).

## Development

```bash
node tests/model.test.js   # parsing, alerts, duration formatting
bash tests/cli.test.sh     # every launcher is stubbed; runs in a temp dir
omarchy plugin validate .
```

## License

MIT. See [LICENSE](LICENSE).
