#!/bin/zsh
# Registers the `workstream` MCP server and its hooks for Claude Code (user scope), Codex and Antigravity CLI.
# Without --yes it only prints what it would change. Safe to run again: it changes only what's missing.
#
# Usage: scripts/register-workstream.sh [--yes]              register
#        scripts/register-workstream.sh --uninstall [--yes]  remove what this script added
#
# What it changes:
#   - Claude Code: `claude mcp add --scope user workstream -- <app>/Contents/MacOS/workstream-mcp`
#   - ~/.claude/settings.json: permissions.allow += "mcp__workstream__*"; hooks.SessionStart += one entry
#     (matcher startup|resume|compact → `workstream-mcp context`); hooks.UserPromptSubmit += one entry
#     (`workstream-mcp prompt-context`); hooks.SubagentStart += one entry (`workstream-mcp subagent-context`, so
#     sub-agents start with the workstream); an existing command status line is wrapped in
#     `workstream-mcp statusline -- '<command>'` (for the app's Stats; its output is unchanged). Existing
#     hooks are kept. A backup is written next to it first.
#   - ~/.codex/config.toml: a [mcp_servers.workstream] table. Codex starts MCP servers with a trimmed environment, so
#     the table passes the tab's WORKSTREAM_TAB_ID and WORKSTREAM_ID through (env_vars).
#   - ~/.gemini/config/mcp_config.json (Antigravity CLI, when it's installed): mcpServers.workstream.
#   - When the app bundles agentde-msg (messages between agents): the same three for its `agentde-msg` server
#     (Codex's table passes AGENTDE_MSG_SOCKET), plus permissions.allow "mcp__agentde-msg__*" and a PostToolUse
#     hook (`agentde-msg hook`) that hands Claude its messages mid-turn.
# The servers and hooks do nothing outside the app (see docs/WORKSTREAMS.md and agentde-msg's README).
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

# WORKSTREAM_APP names the app whose server to register; run from inside an app's Resources, that app; else
# this build's (scripts/brand.sh).
[[ ${0:A} == *.app/Contents/Resources/* ]] && WORKSTREAM_APP=${WORKSTREAM_APP:-${0:A:h:h:h}}
source "${0:A:h}/brand.sh"
APP=${WORKSTREAM_APP:-/Applications/$APP_NAME.app}
[[ -d $APP || -n ${WORKSTREAM_APP:-} ]] || APP=$HOME/Applications/$APP_NAME.app
BIN=$APP/Contents/MacOS/workstream-mcp
if [[ $UNINSTALL == 0 && ! -x $BIN ]]; then
  echo "No $BIN. Install the app first." >&2
  exit 1
fi
SETTINGS=$HOME/.claude/settings.json
CODEX=$HOME/.codex/config.toml
# AGY_DIR: another ~/.gemini (tests).
AGY_MCP=${AGY_DIR:-$HOME/.gemini}/config/mcp_config.json
AGY_DATA=${AGY_DIR:-$HOME/.gemini}/antigravity-cli

say() { print -r -- "$@"; }
# Each file is backed up once per run, before its first change, so a later step can't overwrite the original backup.
export WS_BACKED_UP=$(mktemp)
trap 'rm -f "$WS_BACKED_UP"' EXIT
# Claude Code's steps need its CLI; without it they're skipped and the rest still runs.
have_claude() { command -v claude >/dev/null 2>&1; }
# Claude Code's settings are left alone when it isn't installed (no command, no ~/.claude). Lines starting "Note:"
# aren't changes (the app's Connect reads the dry run's other lines as what's left to do).
CLAUDE_SETTINGS=$SETTINGS
have_claude || [[ -d ${SETTINGS:h} ]] || CLAUDE_SETTINGS=""
[[ $APPLY == 1 ]] || say "Dry run: nothing is changed. Run again with --yes to apply."

# 1. Claude Code MCP server (user scope).
current=$(have_claude && claude mcp get workstream 2>/dev/null | sed -n 's/^ *Command: *//p' | head -1 || true)
if ! have_claude; then
  say "Note: no claude command on PATH, so Claude Code's MCP server is skipped"
elif [[ $UNINSTALL == 1 ]]; then
  if [[ -n $current ]]; then
    say "Claude: remove the user-scope MCP server 'workstream' ($current)"
    [[ $APPLY == 1 ]] && claude mcp remove --scope user workstream >/dev/null
  fi
elif [[ $current != "$BIN" ]]; then
  [[ -n $current ]] && say "Claude: replace the MCP server 'workstream' ($current)"
  say "Claude: claude mcp add --scope user workstream -- $BIN"
  if [[ $APPLY == 1 ]]; then
    [[ -n $current ]] && claude mcp remove --scope user workstream >/dev/null 2>&1 || true
    claude mcp add --scope user workstream -- "$BIN" >/dev/null
  fi
fi

# 2. ~/.claude/settings.json: the allow rule and the two hooks.
python3 -I - "$CLAUDE_SETTINGS" "$BIN" "$APPLY" "$UNINSTALL" <<'PY'
import json, os, shlex, shutil, sys
path, binary, apply, uninstall = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"
if not path: sys.exit(0)   # Claude Code isn't installed
settings = json.load(open(path)) if os.path.exists(path) else {}
before = json.dumps(settings, sort_keys=True)
def sh(p):
    """The binary as one shell word: double-quoted as before for ordinary paths, fully quoted when it has
    characters a double-quoted string would still expand ($, `, \\, !, ")."""
    return shlex.quote(p) if set(p) & set('$`\\!"') else f'"{p}"'
rule = "mcp__workstream__*"
wanted = {
    "SessionStart": {"matcher": "startup|resume|compact",
                     "hooks": [{"type": "command", "command": f'{sh(binary)} context'}]},
    "UserPromptSubmit": {"hooks": [{"type": "command", "command": f'{sh(binary)} prompt-context'}]},
    "SubagentStart": {"hooks": [{"type": "command", "command": f'{sh(binary)} subagent-context'}]},
}
def ours(entry):
    """A hook entry this script added: one whose commands run workstream-mcp."""
    return any("workstream-mcp" in h.get("command", "") for h in entry.get("hooks", []))
allow = settings.setdefault("permissions", {}).setdefault("allow", [])
hooks = settings.setdefault("hooks", {})
if uninstall:
    if rule in allow:
        allow.remove(rule); print(f"settings.json: remove permissions.allow {rule}")
    for event in wanted:
        kept = [e for e in hooks.get(event, []) if not ours(e)]
        if len(kept) != len(hooks.get(event, [])):
            print(f"settings.json: remove the workstream {event} hook")
            hooks[event] = kept
else:
    if rule not in allow:
        allow.append(rule); print(f"settings.json: add permissions.allow {rule}")
    for event, entry in wanted.items():
        entries = hooks.setdefault(event, [])
        mine = [e for e in entries if ours(e)]
        if mine != [entry]:
            print(f"settings.json: {'update' if mine else 'add'} the {event} hook: {entry['hooks'][0]['command']}"
                  + (f" (matcher {entry['matcher']})" if 'matcher' in entry else ""))
            hooks[event] = [e for e in entries if not ours(e)] + [entry]
# The status line: your command runs inside `workstream-mcp statusline -- '<command>'`, which saves Claude's
# status input for the app's Stats and prints your command's output unchanged. Only an existing command
# status line is wrapped; uninstalling puts the original command back exactly.
wrapper = f'{sh(binary)} statusline -- '
line = settings.get("statusLine")
if isinstance(line, dict) and line.get("type") == "command" and isinstance(line.get("command"), str):
    command = line["command"]
    wrapped = "workstream-mcp\" statusline -- " in command
    if uninstall and wrapped:
        rest = command.split("statusline -- ", 1)[1]
        parts = shlex.split(rest)
        original = parts[0] if len(parts) == 1 else rest
        line["command"] = original
        print(f"settings.json: unwrap the status line, back to: {original}")
    elif not uninstall and not wrapped:
        line["command"] = wrapper + shlex.quote(command)
        print(f"settings.json: wrap the status line: {line['command']}")
    elif not uninstall and wrapped and not command.startswith(wrapper):
        # Wrapped by another copy of the app: point it at this one.
        line["command"] = wrapper + command.split("statusline -- ", 1)[1]
        print(f"settings.json: update the status line wrapper: {line['command']}")
# Uninstalling tidies away containers left empty; installing never removes anything.
if uninstall:
    for event in list(hooks):
        if not hooks[event]: del hooks[event]
    if not settings["permissions"]["allow"]: del settings["permissions"]["allow"]
    if not settings["permissions"]: del settings["permissions"]
    if not settings["hooks"]: del settings["hooks"]
else:
    if not settings["permissions"]["allow"]: del settings["permissions"]["allow"]
    if not settings["permissions"]: del settings["permissions"]
    if not settings["hooks"]: del settings["hooks"]
if json.dumps(settings, sort_keys=True) != before and apply:
    if os.path.exists(path) and path not in open(os.environ["WS_BACKED_UP"]).read().split("\n"): shutil.copy2(path, path + ".bak-workstream"); open(os.environ["WS_BACKED_UP"], "a").write(path + "\n")
    tmp = path + ".tmp-workstream"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(tmp, "w") as f: json.dump(settings, f, indent=2); f.write("\n")
    os.replace(tmp, path)
    print(f"settings.json: written (backup: {path}.bak-workstream)")
PY

# 3. Codex.
if [[ -f $CODEX ]] || [[ $UNINSTALL == 0 && -d ${CODEX:h} ]]; then
  python3 -I - "$CODEX" "$BIN" "$APPLY" "$UNINSTALL" <<'PY'
import os, re, shutil, sys
path, binary, apply, uninstall = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"
text = open(path).read() if os.path.exists(path) else ""
table = re.compile(r'(?ms)^\[mcp_servers\.workstream\]\n.*?(?=^\[|\Z)')
# A TOML basic string: backslashes and quotes escaped.
command = '"' + binary.replace('\\', '\\\\').replace('"', '\\"') + '"'
block = (f'[mcp_servers.workstream]\ncommand = {command}\n'
         'env_vars = ["WORKSTREAM_TAB_ID", "WORKSTREAM_ID", "WORKSTREAM_EVERYWHERE"]\n')
found = table.search(text)
new = text
if uninstall:
    if found:
        new = table.sub("", text).rstrip("\n") + "\n"
        print("config.toml: remove [mcp_servers.workstream]")
elif not found:
    new = text.rstrip("\n") + ("\n\n" if text.strip() else "") + block
    print(f'config.toml: add [mcp_servers.workstream] command = "{binary}"')
elif found.group(0).strip() != block.strip():
    new = table.sub(block + "\n", text); print(f'config.toml: update [mcp_servers.workstream]: "{binary}", passing the tab\'s WORKSTREAM_* variables')
if new != text and apply:
    if os.path.exists(path) and path not in open(os.environ["WS_BACKED_UP"]).read().split("\n"): shutil.copy2(path, path + ".bak-workstream"); open(os.environ["WS_BACKED_UP"], "a").write(path + "\n")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp-workstream", "w") as f: f.write(new)
    os.replace(path + ".tmp-workstream", path)
    print(f"config.toml: written (backup: {path}.bak-workstream)")
PY
fi

# 4. Antigravity CLI: it passes the tab's environment to MCP servers, so the server finds the tab's agent.
if [[ -d $AGY_DATA ]]; then
  python3 -I - "$AGY_MCP" "$BIN" "$APPLY" "$UNINSTALL" <<'PY'
import json, os, shutil, sys
path, binary, apply, uninstall = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1"
config = {}
if os.path.exists(path):
    try:
        with open(path) as f: text = f.read()
        config = json.loads(text) if text.strip() else {}   # Antigravity creates it empty
    except ValueError:
        print("mcp_config.json: not plain JSON; left alone. Add a workstream server by hand."); sys.exit(0)
servers = config.setdefault("mcpServers", {})
entry = {"command": binary}
changed = False
if uninstall:
    if "workstream" in servers:
        del servers["workstream"]; changed = True
        print("mcp_config.json: remove the workstream server")
elif servers.get("workstream") != entry:
    print(f"mcp_config.json: {'update' if 'workstream' in servers else 'add'} the workstream server: {binary}")
    servers["workstream"] = entry; changed = True
if changed and apply:
    if os.path.exists(path) and path not in open(os.environ["WS_BACKED_UP"]).read().split("\n"): shutil.copy2(path, path + ".bak-workstream"); open(os.environ["WS_BACKED_UP"], "a").write(path + "\n")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp-workstream", "w") as f: json.dump(config, f, indent=2); f.write("\n")
    os.replace(path + ".tmp-workstream", path)
    print(f"mcp_config.json: written (backup: {path}.bak-workstream)")
PY
fi

# 5. agentde-msg (messages between the agents in AgentDE's tabs), when the app bundles it: its MCP server for
# Claude Code, Codex and Antigravity, and Claude's PostToolUse hook that hands messages over mid-turn. The tabs
# name the app's socket in AGENTDE_MSG_SOCKET; Codex trims MCP servers' environment, so its table passes it on.
MSG=${BIN:h}/agentde-msg
if [[ -x $MSG || $UNINSTALL == 1 ]]; then
  current=$(have_claude && claude mcp get agentde-msg 2>/dev/null | sed -n 's/^ *Command: *//p' | head -1 || true)
  if ! have_claude; then
    say "Note: no claude command on PATH, so agentde-msg's MCP server for Claude Code is skipped"
  elif [[ $UNINSTALL == 1 ]]; then
    if [[ -n $current ]]; then
      say "Claude: remove the user-scope MCP server 'agentde-msg' ($current)"
      [[ $APPLY == 1 ]] && claude mcp remove --scope user agentde-msg >/dev/null
    fi
  elif [[ $current != "$MSG" ]]; then
    [[ -n $current ]] && say "Claude: replace the MCP server 'agentde-msg' ($current)"
    say "Claude: claude mcp add --scope user agentde-msg -- $MSG"
    if [[ $APPLY == 1 ]]; then
      [[ -n $current ]] && claude mcp remove --scope user agentde-msg >/dev/null 2>&1 || true
      claude mcp add --scope user agentde-msg -- "$MSG" >/dev/null
    fi
  fi
  python3 -I - "$CLAUDE_SETTINGS" "$CODEX" "$AGY_MCP" "$AGY_DATA" "$MSG" "$APPLY" "$UNINSTALL" <<'PY'
import json, os, re, shlex, shutil, sys
settings_path, codex_path, agy_path, agy_data, binary = sys.argv[1:6]
apply, uninstall = sys.argv[6] == "1", sys.argv[7] == "1"
def write(path, text, label):
    if not apply: return
    if os.path.exists(path) and path not in open(os.environ["WS_BACKED_UP"]).read().split("\n"): shutil.copy2(path, path + ".bak-workstream"); open(os.environ["WS_BACKED_UP"], "a").write(path + "\n")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp-workstream", "w") as f: f.write(text)
    os.replace(path + ".tmp-workstream", path)
    print(f"{label}: written (backup: {path}.bak-workstream)")
word = shlex.quote(binary) if set(binary) & set('$`\\!"') else f'"{binary}"'

# Claude Code: the allow rule and the PostToolUse hook.
if settings_path:   # Claude Code is installed
    settings = json.load(open(settings_path)) if os.path.exists(settings_path) else {}
    before = json.dumps(settings, sort_keys=True)
    rule = "mcp__agentde-msg__*"
    entry = {"hooks": [{"type": "command", "command": f"{word} hook", "timeout": 5}]}
    ours = lambda e: any("agentde-msg" in h.get("command", "") for h in e.get("hooks", []))
    allow = settings.setdefault("permissions", {}).setdefault("allow", [])
    hooks = settings.setdefault("hooks", {})
    entries = hooks.get("PostToolUse", [])
    if uninstall:
        if rule in allow: allow.remove(rule); print(f"settings.json: remove permissions.allow {rule}")
        kept = [e for e in entries if not ours(e)]
        if len(kept) != len(entries): print("settings.json: remove the agentde-msg PostToolUse hook")
        hooks["PostToolUse"] = kept
    else:
        if rule not in allow: allow.append(rule); print(f"settings.json: add permissions.allow {rule}")
        mine = [e for e in entries if ours(e)]
        if mine != [entry]:
            print(f"settings.json: {'update' if mine else 'add'} the PostToolUse hook: {entry['hooks'][0]['command']}")
            hooks["PostToolUse"] = [e for e in entries if not ours(e)] + [entry]
    if not hooks.get("PostToolUse"): hooks.pop("PostToolUse", None)
    if not settings["permissions"]["allow"]: del settings["permissions"]["allow"]
    if not settings["permissions"]: del settings["permissions"]
    if not settings["hooks"]: del settings["hooks"]
    if json.dumps(settings, sort_keys=True) != before:
        write(settings_path, json.dumps(settings, indent=2) + "\n", "settings.json")

# Codex: a [mcp_servers.agentde-msg] table passing the socket's variable through.
if os.path.exists(codex_path) or (not uninstall and os.path.isdir(os.path.dirname(codex_path))):
    text = open(codex_path).read() if os.path.exists(codex_path) else ""
    table = re.compile(r'(?ms)^\[mcp_servers\.agentde-msg\]\n.*?(?=^\[|\Z)')
    command = '"' + binary.replace('\\', '\\\\').replace('"', '\\"') + '"'
    block = f'[mcp_servers.agentde-msg]\ncommand = {command}\nenv_vars = ["AGENTDE_MSG_SOCKET"]\n'
    found = table.search(text)
    new = text
    if uninstall:
        if found: new = table.sub("", text).rstrip("\n") + "\n"; print("config.toml: remove [mcp_servers.agentde-msg]")
    elif not found:
        new = text.rstrip("\n") + ("\n\n" if text.strip() else "") + block
        print(f'config.toml: add [mcp_servers.agentde-msg] command = "{binary}"')
    elif found.group(0).strip() != block.strip():
        new = table.sub(block + "\n", text); print(f'config.toml: update [mcp_servers.agentde-msg]: "{binary}"')
    if new != text: write(codex_path, new, "config.toml")

# Antigravity CLI.
if os.path.isdir(agy_data):
    config, skip = {}, False
    if os.path.exists(agy_path):
        try:
            raw = open(agy_path).read()
            config = json.loads(raw) if raw.strip() else {}
        except ValueError:
            print("mcp_config.json: not plain JSON; left alone. Add the agentde-msg server by hand."); skip = True
    if not skip:
        servers = config.setdefault("mcpServers", {})
        changed = False
        if uninstall:
            if "agentde-msg" in servers: del servers["agentde-msg"]; changed = True; print("mcp_config.json: remove the agentde-msg server")
        elif servers.get("agentde-msg") != {"command": binary}:
            print(f"mcp_config.json: {'update' if 'agentde-msg' in servers else 'add'} the agentde-msg server: {binary}")
            servers["agentde-msg"] = {"command": binary}; changed = True
        if changed: write(agy_path, json.dumps(config, indent=2) + "\n", "mcp_config.json")
PY
fi
