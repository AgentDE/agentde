#!/bin/zsh
# Gives Codex and Antigravity tabs a status dot: adds hooks to ~/.codex/hooks.json and ~/.gemini/config/hooks.json
# (Antigravity CLI's global hooks) that report working, needs-you and idle to AgentDE through $AGENTDE_STATUS_FILE (see "Agent status" in
# docs/GUIDE.md). Outside AgentDE they do nothing. Without --yes it only prints what it would change. Safe to run
# again. A backup is written next to each file.
#
# Usage: scripts/register-agent-status.sh [--yes]              register
#        scripts/register-agent-status.sh --uninstall [--yes]  remove what this script added
#
# Codex runs a new or changed hook only after you trust it: run /hooks in Codex once afterwards.
set -euo pipefail

APPLY=0
UNINSTALL=0
for arg in "$@"; do
  case $arg in
    --yes) APPLY=1 ;;
    --uninstall) UNINSTALL=1 ;;
    *) echo "usage: $0 [--uninstall] [--yes]" >&2; exit 2 ;;
  esac
done

CODEX_HOOKS=${CODEX_HOME:-$HOME/.codex}/hooks.json
# AGY_DIR: another ~/.gemini (tests). Antigravity CLI keeps its data in antigravity-cli/ and reads hooks from config/.
AGY_HOOKS=${AGY_DIR:-$HOME/.gemini}/config/hooks.json
AGY_DATA=${AGY_DIR:-$HOME/.gemini}/antigravity-cli

register() {
python3 -I - "$1" "$2" "$APPLY" "$UNINSTALL" <<'PY'
import json, os, shutil, sys
path, agent, apply, uninstall = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"

# The same command as HookStatus.hookCommand in the app (a test keeps them equal).
def command(state):
    return ('in=$(cat 2>/dev/null); [ -n "${AGENTDE_STATUS_FILE-}" ] && { s=$(printf \'%s\' "$in" | sed -nE '
            + '\'s/.*"(session_id|conversationId)"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_-]*)".*/\\2/p\' | head -n 1); '
            + 'printf \'%s %s\\n\' ' + state + ' "$PPID" > "$AGENTDE_STATUS_FILE"; '
            + '[ -n "$s" ] && printf \'session %s\\n\' "$s" >> "$AGENTDE_STATUS_FILE"; } 2>/dev/null; exit 0')

# Each agent's events. Antigravity has no event for a permission prompt, so its tabs never turn amber from a hook.
WANTED = {
    "codex": {"SessionStart": "idle", "UserPromptSubmit": "working", "PostToolUse": "working",
              "PermissionRequest": "needs-you", "Stop": "idle"},
    "antigravity": {"SessionStart": "idle", "PreInvocation": "working", "PostToolUse": "working", "Stop": "idle"},
}[agent]

def ours(entry):
    return any("AGENTDE_STATUS_FILE" in h.get("command", "") for h in entry.get("hooks", []))

config = {}
if os.path.exists(path):
    try:
        with open(path) as f:
            config = json.load(f)
    except ValueError:
        print(f"{path}: not plain JSON (comments?); left alone. Add the hooks by hand, see docs/GUIDE.md.")
        sys.exit(0)
changes = []
if agent == "antigravity":
    # Antigravity's hooks.json maps a hook's name to its events, each a list of commands; ours is "agentde-status".
    group = {event: [{"type": "command", "command": command(state), "timeout": 5}] for event, state in WANTED.items()}
    if uninstall:
        if config.pop("agentde-status", None) is not None:
            changes.append("remove the agentde-status hooks")
    elif config.get("agentde-status") != group:
        changes.append(f"{'update' if 'agentde-status' in config else 'add'} the agentde-status hooks: "
                       + ", ".join(f"{event} reports {state}" for event, state in WANTED.items()))
        config["agentde-status"] = group
hooks = config.setdefault("hooks", {}) if agent == "codex" else {}
for event, state in (WANTED.items() if agent == "codex" else []):
    entries = hooks.get(event, [])
    kept = [e for e in entries if not ours(e)]
    if uninstall:
        if len(kept) != len(entries):
            changes.append(f"remove the AgentDE status hook from {event}")
        hooks[event] = kept
    else:
        entry = {"hooks": [{"type": "command", "command": command(state), "timeout": 5}]}
        if entry not in entries:
            changes.append(f"{'update' if len(kept) != len(entries) else 'add'} the {event} hook: report {state}")
            hooks[event] = kept + [entry]
for event in list(hooks):
    if not hooks[event]:
        del hooks[event]
if not hooks and "hooks" in config:
    del config["hooks"]

if not changes:
    print(f"{path}: nothing to change.")
    sys.exit(0)
for change in changes:
    print(f"{path}: {change}")
if not apply:
    print("Dry run: run again with --yes to apply.")
    sys.exit(0)
if os.path.exists(path):
    shutil.copy2(path, path + ".bak-agentde")
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path, "w") as f:
    json.dump(config, f, indent=2)
    f.write("\n")
print("Done. In Codex, run /hooks once to trust the new hooks." if agent == "codex" else "Done. New Antigravity sessions pick them up (/hooks lists them).")
PY
}

if [[ -d ${CODEX_HOOKS:h} ]]; then register "$CODEX_HOOKS" codex; else echo "No Codex folder at ${CODEX_HOOKS:h}; skipping Codex."; fi
if [[ -d $AGY_DATA ]]; then register "$AGY_HOOKS" antigravity; else echo "No Antigravity CLI data at $AGY_DATA; skipping Antigravity."; fi
