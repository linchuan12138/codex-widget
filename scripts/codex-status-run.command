#!/bin/zsh
set -u
unsetopt bg_nice 2>/dev/null || true

SCRIPT_DIR="${0:A:h}"
MESSAGE="${1:-正在执行已批准操作}"

if [[ $# -gt 0 ]]; then
  shift
fi
if [[ "${1:-}" == "--" ]]; then
  shift
fi
if [[ $# -eq 0 ]]; then
  echo "Usage: ${0:t} [running-message] -- command [args...]"
  exit 64
fi

"${SCRIPT_DIR}/codex-status.command" running "${MESSAGE}" >/dev/null
HEARTBEAT_PID=""
heartbeat_status() {
  while true; do
    /bin/sleep 20 || exit 0
    "${SCRIPT_DIR}/codex-status.command" running "${MESSAGE}" >/dev/null || true
  done
}
heartbeat_status &
HEARTBEAT_PID="$!"

cleanup_status() {
  if [[ -n "${HEARTBEAT_PID}" ]]; then
    /bin/kill "${HEARTBEAT_PID}" 2>/dev/null || true
    wait "${HEARTBEAT_PID}" 2>/dev/null || true
    HEARTBEAT_PID=""
  fi
  "${SCRIPT_DIR}/codex-status.command" done "已完成批准操作" >/dev/null || true
}
trap cleanup_status EXIT INT TERM
"$@"
EXIT_CODE=$?
trap - EXIT INT TERM
cleanup_status
exit "${EXIT_CODE}"
