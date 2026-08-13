#!/bin/zsh
set -euo pipefail

ACTION="${1:-}"
SCRIPT_DIR="${0:A:h}"
ENGINE="${SCRIPT_DIR}/codex_status_engine.py"
STATUS_DIR="${CODEX_STATUS_DIR:-${HOME}/.codex-status}"
CODEX_HOME="${CODEX_HOME:-${HOME}/.codex}"
SESSIONS_DIR="${CODEX_STATUS_SESSIONS_DIR:-${CODEX_HOME}/sessions}"
PROJECT_ID="${CODEX_STATUS_PROJECT_ID:-manual:$(printf "%s" "${PWD}" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')}"
PROJECT_NAME="${CODEX_STATUS_PROJECT_NAME:-${PWD:t}}"

if [[ $# -gt 0 ]]; then
  shift
fi
MESSAGE="$*"

case "${ACTION}" in
  working|running)
    EVENT="task_started"
    MESSAGE="${MESSAGE:-${PROJECT_NAME} 正在处理}"
    ;;
  waiting|wait|approval|approve)
    EVENT="user_action_opened"
    MESSAGE="${MESSAGE:-${PROJECT_NAME} 等待你操作}"
    ;;
  done|idle|stop|finish)
    EVENT="task_completed"
    MESSAGE="${MESSAGE:-${PROJECT_NAME} 已完成}"
    ;;
  clear)
    EVENT="clear_manual"
    PROJECT_ID="manual:clear"
    MESSAGE="${MESSAGE:-没有手动任务在运行}"
    ;;
  *)
    echo "Usage: ${0:t} running|working|waiting|approval|done|idle|stop|clear [message]"
    exit 64
    ;;
esac

exec /usr/bin/python3 "${ENGINE}" record \
  --status-file "${STATUS_DIR}/state.json" \
  --events-file "${STATUS_DIR}/observations.jsonl" \
  --sessions-dir "${SESSIONS_DIR}" \
  --lock-file "${STATUS_DIR}/state.lock" \
  --event "${EVENT}" \
  --session-id "${PROJECT_ID}" \
  --project-name "${PROJECT_NAME}" \
  --message "${MESSAGE}"
