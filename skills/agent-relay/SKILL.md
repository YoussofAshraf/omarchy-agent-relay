---
name: agent-relay
description: >
  Check AI coding agent usage limits and hand off tasks across agents (Claude Code,
  OpenCode, pi, Gemini, Codex, Hermes) using Agent Relay's local CLI and private
  `.relay/handoff.md` snapshots. Use when an agent is nearing its quota limit, when
  resuming a task from `.relay/handoff.md`, or when cleaning up completed handoffs.
---

# Agent Relay

Agent Relay is an Omarchy shell plugin and local CLI (`bin/agent-relay`) that watches
agent usage limits and hands work to another installed agent without calling any LLM
or external API.

## Commands

Locate the CLI at `~/.config/omarchy/plugins/io.github.youssofashraf.agent-relay/bin/agent-relay`
(or `bin/agent-relay` inside a local clone):

```bash
# Check usage percentages, active agent, bound project, and suggested next agent
agent-relay status
agent-relay status --json

# Write .relay/handoff.md and open the next available agent in this project
agent-relay handoff --dir .

# Write the handoff only (do not launch another agent yet)
agent-relay handoff --dir . --no-launch

# Hand off to a specific agent with a short note and optional MCP memory hint
agent-relay handoff --dir . --to opencode --note "Finish unit tests in auth.ts" --memory cachly

# Clean up Relay-created handoff files once the task is complete
agent-relay clean --dir .
agent-relay clean --dir . --older-than 7

# Inspect recent handoffs
agent-relay log
agent-relay log --json 10
```

## Resuming from a Handoff

When asked to continue work from `.relay/handoff.md`:

1. Read `.relay/handoff.md` in the project root.
2. Verify the current git status and edited files before making changes (the previous
   agent may have stopped mid-edit).
3. Continue from the next unfinished step without repeating completed work.
4. When the task is finished, run `agent-relay clean --dir .` if the user wants old
   handoff snapshots removed.

## Safety Guarantees

- `.relay/` is created privately (`0700`) with `0600` handoff files and a `.gitignore`
  containing `*`; Relay verifies `git check-ignore` before writing any transcript.
- Best-effort redaction strips API keys, tokens, and bearer headers from handoff text.
- `agent-relay clean` only removes files recorded in Relay's own log whose `device:inode`
  still matches; user files in `.relay/` are never deleted.
