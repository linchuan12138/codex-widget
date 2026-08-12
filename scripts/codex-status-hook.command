#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
ENGINE="${SCRIPT_DIR}/codex_status_engine.py"
STATUS_DIR="${CODEX_STATUS_DIR:-${HOME}/.codex-status}"
CODEX_HOME="${CODEX_HOME:-${HOME}/.codex}"
SESSIONS_DIR="${CODEX_STATUS_SESSIONS_DIR:-${CODEX_HOME}/sessions}"
DEFAULT_CWD="${CODEX_STATUS_DEFAULT_CWD:-}"

if [[ ! -f "${ENGINE}" ]]; then
  exit 0
fi

INPUT_FILE="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/codex-status-hook.XXXXXX.json")"
trap '/bin/rm -f "${INPUT_FILE}"' EXIT INT TERM
/bin/cat >"${INPUT_FILE}"

/usr/bin/python3 - "${ENGINE}" "${STATUS_DIR}" "${SESSIONS_DIR}" "${DEFAULT_CWD}" "${INPUT_FILE}" <<'PY'
import json
import pathlib
import subprocess
import sys

engine, status_dir, sessions_dir, default_cwd, input_file = sys.argv[1:]
try:
    with open(input_file, "r", encoding="utf-8") as handle:
        payload = json.load(handle)
except Exception:
    sys.exit(0)

raw_event = str(payload.get("hook_event_name", ""))
event_aliases = {
    "userpromptsubmit": "UserPromptSubmit",
    "permissionrequest": "PermissionRequest",
    "pretooluse": "PreToolUse",
    "posttooluse": "PostToolUse",
    "stop": "Stop",
}
hook_event = event_aliases.get(raw_event.replace("_", "").lower(), raw_event)
event_map = {
    "UserPromptSubmit": "task_started",
    "PermissionRequest": "user_action_opened",
    "PreToolUse": "user_action_resolved",
    "PostToolUse": "user_action_resolved",
    "Stop": "task_completed",
}
event = event_map.get(hook_event)
if not event:
    sys.exit(0)

session_id = payload.get("session_id") or payload.get("sessionId") or payload.get("thread_id") or payload.get("threadId")
turn_id = payload.get("turn_id") or payload.get("turnId")
if not session_id:
    if not turn_id:
        sys.exit(0)
    session_id = f"turn:{turn_id}"

action_id = (
    payload.get("action_id")
    or payload.get("actionId")
    or payload.get("request_id")
    or payload.get("requestId")
    or payload.get("tool_use_id")
    or payload.get("toolUseId")
    or payload.get("call_id")
    or payload.get("callId")
)
cwd = payload.get("cwd") or default_cwd
project_name = pathlib.Path(cwd).name if cwd else "Codex"
messages = {
    "task_started": f"{project_name} 正在处理",
    "user_action_opened": f"{project_name} 等待你操作",
    "user_action_resolved": f"{project_name} 正在处理",
    "task_completed": f"{project_name} 已完成",
}

command = [
    "/usr/bin/python3", engine, "record",
    "--status-file", str(pathlib.Path(status_dir) / "state.json"),
    "--events-file", str(pathlib.Path(status_dir) / "observations.jsonl"),
    "--sessions-dir", sessions_dir,
    "--lock-file", str(pathlib.Path(status_dir) / "state.lock"),
    "--event", event,
    "--session-id", str(session_id),
    "--project-name", project_name,
    "--message", messages[event],
]
if turn_id:
    command.extend(["--turn-id", str(turn_id)])
if action_id:
    command.extend(["--action-id", str(action_id)])
subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

if hook_event in {"UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"}:
    print(json.dumps({"continue": True}, ensure_ascii=False))
PY
