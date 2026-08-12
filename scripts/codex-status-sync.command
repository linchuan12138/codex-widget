#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
STATUS_DIR="${CODEX_STATUS_DIR:-${HOME}/.codex-status}"
CODEX_HOME="${CODEX_HOME:-${HOME}/.codex}"
SESSIONS_DIR="${CODEX_STATUS_SESSIONS_DIR:-${CODEX_HOME}/sessions}"
DEBUG_ARGS=()

if [[ "${CODEX_STATUS_DEBUG:-0}" == "1" ]]; then
  DEBUG_ARGS=(--debug)
fi

exec /usr/bin/python3 "${SCRIPT_DIR}/codex_status_engine.py" sync \
  --status-file "${STATUS_DIR}/state.json" \
  --events-file "${STATUS_DIR}/observations.jsonl" \
  --sessions-dir "${SESSIONS_DIR}" \
  --lock-file "${STATUS_DIR}/state.lock" \
  "${DEBUG_ARGS[@]}"
