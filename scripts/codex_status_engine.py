#!/usr/bin/env python3
from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterable, Optional


SESSION_ID_PATTERN = re.compile(
    r"-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$"
)
CALL_TYPES = {"function_call", "custom_tool_call", "local_shell_call"}
OUTPUT_TYPES = {"function_call_output", "custom_tool_call_output", "local_shell_call_output"}
USER_ACTION_TOOLS = {"request_user_input", "request_permissions"}
TERMINAL_EVENTS = {"task_complete", "turn_aborted"}


@dataclass(frozen=True)
class EngineConfig:
    scan_days: float = 3
    activity_ttl_seconds: float = 120
    provisional_hook_ttl_seconds: float = 30
    pending_tool_ttl_seconds: float = 1800
    waiting_action_ttl_seconds: float = 43200
    observation_days: float = 3


@dataclass
class PendingCall:
    call_id: str
    name: str
    opened_at: datetime

    @property
    def requires_user(self) -> bool:
        return self.name in USER_ACTION_TOOLS


@dataclass
class RolloutTask:
    session_id: str
    turn_id: str
    name: str
    started_at: datetime
    last_activity_at: datetime
    approvals_reviewer: Optional[str] = None
    last_autonomous_at: Optional[datetime] = None
    last_user_action_resolved_at: Optional[datetime] = None
    terminal_at: Optional[datetime] = None
    pending_calls: dict[str, PendingCall] = field(default_factory=dict)


@dataclass(frozen=True)
class Observation:
    event: str
    observed_at: datetime
    session_id: str
    turn_id: Optional[str]
    action_id: Optional[str]
    project_name: str
    message: str
    sequence: int


def parse_timestamp(value: Any) -> Optional[datetime]:
    if not isinstance(value, str) or not value:
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def format_timestamp(value: datetime) -> str:
    return value.astimezone(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def payload_from(item: dict[str, Any]) -> dict[str, Any]:
    payload = item.get("payload")
    return payload if isinstance(payload, dict) else {}


def nested_value(source: dict[str, Any], *keys: str) -> Any:
    current: Any = source
    for key in keys:
        if not isinstance(current, dict):
            return None
        current = current.get(key)
    return current


def extract_turn_id(payload: dict[str, Any], item: dict[str, Any]) -> Optional[str]:
    candidates = [
        payload.get("turn_id"),
        payload.get("turnId"),
        item.get("turn_id"),
        item.get("turnId"),
        nested_value(payload, "internal_chat_message_metadata_passthrough", "turn_id"),
        nested_value(payload, "internal_chat_message_metadata_passthrough", "turnId"),
        nested_value(payload, "metadata", "turn_id"),
        nested_value(payload, "metadata", "turnId"),
    ]
    for candidate in candidates:
        if isinstance(candidate, str) and candidate and not candidate.startswith("auto-compact-"):
            return candidate
    return None


def extract_call_id(payload: dict[str, Any]) -> Optional[str]:
    for key in ("call_id", "callId", "tool_use_id", "toolUseId", "id"):
        value = payload.get(key)
        if isinstance(value, str) and value:
            return value
    return None


def session_id_from_path(path: Path) -> str:
    match = SESSION_ID_PATTERN.search(path.name)
    return match.group(1) if match else path.stem


def project_name_from_cwd(cwd: Optional[str], fallback: str) -> str:
    if cwd:
        name = Path(cwd).name
        if name:
            return name
    return fallback[:8] if fallback else "Codex"


def latest_open_task(tasks: dict[str, RolloutTask]) -> Optional[RolloutTask]:
    candidates = [task for task in tasks.values() if task.terminal_at is None]
    return max(candidates, key=lambda task: task.started_at) if candidates else None


def scan_rollout(path: Path) -> list[RolloutTask]:
    path_session_id = session_id_from_path(path)
    rollout_id: Optional[str] = None
    declared_session_id: Optional[str] = None
    cwd: Optional[str] = None
    tasks: dict[str, RolloutTask] = {}
    call_to_turn: dict[str, str] = {}
    current_turn_id: Optional[str] = None

    try:
        handle = path.open("r", encoding="utf-8")
    except OSError:
        return []

    with handle:
        for line in handle:
            try:
                item = json.loads(line)
            except Exception:
                continue
            if not isinstance(item, dict):
                continue

            payload = payload_from(item)
            timestamp = parse_timestamp(item.get("timestamp"))
            if timestamp is None:
                continue

            outer_type = item.get("type")
            inner_type = payload.get("type")

            if outer_type == "session_meta":
                rollout_id = payload.get("id") or rollout_id
                declared_session_id = payload.get("session_id") or declared_session_id
                cwd = payload.get("cwd") or cwd
                continue

            if outer_type == "turn_context":
                cwd = payload.get("cwd") or cwd

            session_id = declared_session_id or rollout_id or path_session_id
            turn_id = extract_turn_id(payload, item)

            if outer_type == "event_msg" and inner_type == "task_started" and turn_id:
                current_turn_id = turn_id
                tasks[turn_id] = RolloutTask(
                    session_id=session_id,
                    turn_id=turn_id,
                    name=project_name_from_cwd(cwd, session_id),
                    started_at=timestamp,
                    last_activity_at=timestamp,
                )
                continue

            if outer_type == "event_msg" and inner_type in TERMINAL_EVENTS and turn_id:
                task = tasks.get(turn_id)
                if task:
                    task.terminal_at = timestamp
                    task.last_activity_at = max(task.last_activity_at, timestamp)
                    task.pending_calls.clear()
                if current_turn_id == turn_id:
                    current_turn_id = None
                continue

            call_id = extract_call_id(payload)
            if inner_type in OUTPUT_TYPES and call_id:
                output_turn_id = turn_id or call_to_turn.get(call_id) or current_turn_id
                task = tasks.get(output_turn_id) if output_turn_id else None
                if task:
                    completed_call = task.pending_calls.pop(call_id, None)
                    task.last_activity_at = max(task.last_activity_at, timestamp)
                    if completed_call:
                        if completed_call.requires_user:
                            task.last_user_action_resolved_at = timestamp
                        else:
                            task.last_autonomous_at = timestamp
                call_to_turn.pop(call_id, None)
                continue

            effective_turn_id = turn_id or current_turn_id
            task = tasks.get(effective_turn_id) if effective_turn_id else None
            if task is None or task.terminal_at is not None:
                task = latest_open_task(tasks)

            if task:
                task.last_activity_at = max(task.last_activity_at, timestamp)
                if outer_type == "turn_context":
                    approvals_reviewer = payload.get("approvals_reviewer")
                    if isinstance(approvals_reviewer, str) and approvals_reviewer:
                        task.approvals_reviewer = approvals_reviewer
                if inner_type in CALL_TYPES and call_id:
                    name = payload.get("name") or payload.get("tool_name") or "tool"
                    task.pending_calls[call_id] = PendingCall(call_id, str(name), timestamp)
                    call_to_turn[call_id] = task.turn_id
                    if str(name) not in USER_ACTION_TOOLS:
                        task.last_autonomous_at = timestamp

    if declared_session_id and rollout_id and declared_session_id != rollout_id:
        return []

    final_session_id = declared_session_id or rollout_id or path_session_id
    final_name = project_name_from_cwd(cwd, final_session_id)
    for task in tasks.values():
        task.session_id = final_session_id
        task.name = final_name
    return list(tasks.values())


def scan_sessions(sessions_dir: Path, now: datetime, config: EngineConfig) -> list[RolloutTask]:
    if not sessions_dir.exists():
        return []
    mtime_cutoff = now.timestamp() - config.scan_days * 86400
    tasks_by_id: dict[tuple[str, str], RolloutTask] = {}
    for path in sessions_dir.rglob("rollout-*.jsonl"):
        try:
            if path.stat().st_mtime < mtime_cutoff:
                continue
        except OSError:
            continue
        for task in scan_rollout(path):
            key = (task.session_id, task.turn_id)
            existing = tasks_by_id.get(key)
            if existing is None:
                tasks_by_id[key] = task
                continue
            existing.started_at = min(existing.started_at, task.started_at)
            existing.last_activity_at = max(existing.last_activity_at, task.last_activity_at)
            if task.approvals_reviewer:
                existing.approvals_reviewer = task.approvals_reviewer
            if task.last_autonomous_at and (
                existing.last_autonomous_at is None or task.last_autonomous_at > existing.last_autonomous_at
            ):
                existing.last_autonomous_at = task.last_autonomous_at
            if task.last_user_action_resolved_at and (
                existing.last_user_action_resolved_at is None
                or task.last_user_action_resolved_at > existing.last_user_action_resolved_at
            ):
                existing.last_user_action_resolved_at = task.last_user_action_resolved_at
            if task.terminal_at and (existing.terminal_at is None or task.terminal_at > existing.terminal_at):
                existing.terminal_at = task.terminal_at
                existing.pending_calls.clear()
            elif existing.terminal_at is None:
                existing.pending_calls.update(task.pending_calls)
    return list(tasks_by_id.values())


def load_observations(events_file: Path, now: datetime, config: EngineConfig) -> list[Observation]:
    cutoff = now - timedelta(days=config.observation_days)
    observations: list[Observation] = []
    try:
        lines = events_file.read_text(encoding="utf-8").splitlines()
    except OSError:
        return []

    for sequence, line in enumerate(lines[-10000:]):
        try:
            item = json.loads(line)
        except Exception:
            continue
        if not isinstance(item, dict):
            continue
        observed_at = parse_timestamp(item.get("observedAt"))
        event = item.get("event")
        session_id = item.get("sessionId")
        if observed_at is None or observed_at < cutoff:
            continue
        if not isinstance(event, str) or not isinstance(session_id, str) or not session_id:
            continue
        observations.append(
            Observation(
                event=event,
                observed_at=observed_at,
                session_id=session_id,
                turn_id=item.get("turnId") if isinstance(item.get("turnId"), str) else None,
                action_id=item.get("actionId") if isinstance(item.get("actionId"), str) else None,
                project_name=str(item.get("projectName") or "Codex"),
                message=str(item.get("message") or ""),
                sequence=sequence,
            )
        )

    latest_manual_clear = max(
        (observation.observed_at for observation in observations if observation.event == "clear_manual"),
        default=None,
    )
    if latest_manual_clear:
        observations = [
            observation
            for observation in observations
            if observation.event != "clear_manual"
            and not (
                observation.session_id.startswith("manual:")
                and observation.observed_at <= latest_manual_clear
            )
        ]
    return observations


def matching_observations(task: RolloutTask, observations: Iterable[Observation]) -> list[Observation]:
    return [
        observation
        for observation in observations
        if observation.session_id == task.session_id
        and (observation.turn_id is None or observation.turn_id == task.turn_id)
        and observation.observed_at >= task.started_at - timedelta(seconds=5)
    ]


def latest_observation(observations: Iterable[Observation], events: set[str]) -> Optional[Observation]:
    candidates = [observation for observation in observations if observation.event in events]
    if not candidates:
        return None
    return max(candidates, key=lambda observation: (observation.observed_at, observation.sequence))


def classify_task(
    task: RolloutTask,
    observations: list[Observation],
    now: datetime,
    config: EngineConfig,
) -> Optional[dict[str, Any]]:
    if task.terminal_at is not None:
        return None

    relevant = matching_observations(task, observations)
    stopped = latest_observation(relevant, {"task_completed", "task_cancelled"})
    if stopped and stopped.observed_at >= task.started_at:
        return None

    waiting_observation = latest_observation(relevant, {"user_action_opened"})
    resolved_observation = latest_observation(relevant, {"user_action_resolved"})
    permission_review_is_autonomous = task.approvals_reviewer == "auto_review"
    pending_user_calls = [
        call
        for call in task.pending_calls.values()
        if call.requires_user and not (call.name == "request_permissions" and permission_review_is_autonomous)
    ]
    pending_tool_calls = [
        call
        for call in task.pending_calls.values()
        if not call.requires_user or (call.name == "request_permissions" and permission_review_is_autonomous)
    ]

    newest_pending_user_at = max((call.opened_at for call in pending_user_calls), default=None)
    if newest_pending_user_at:
        if (now - newest_pending_user_at).total_seconds() <= config.waiting_action_ttl_seconds:
            message = (
                waiting_observation.message
                if waiting_observation and waiting_observation.message
                else f"{task.name} 等待你操作"
            )
            return project_snapshot(task, "waiting", message, newest_pending_user_at)
        return None

    resolved_candidates = [
        value
        for value in (
            resolved_observation.observed_at if resolved_observation else None,
            task.last_user_action_resolved_at,
            task.last_autonomous_at,
        )
        if value is not None
    ]
    resolved_at = max(resolved_candidates, default=None)
    if not permission_review_is_autonomous and waiting_observation and (
        resolved_at is None or waiting_observation.observed_at > resolved_at
    ):
        if (
            now - waiting_observation.observed_at
        ).total_seconds() <= config.waiting_action_ttl_seconds:
            message = waiting_observation.message or f"{task.name} 等待你操作"
            return project_snapshot(
                task,
                "waiting",
                message,
                waiting_observation.observed_at,
            )
        return None

    fresh_pending_tool = max(
        (call.opened_at for call in pending_tool_calls),
        default=None,
    )
    if fresh_pending_tool and (now - fresh_pending_tool).total_seconds() <= config.pending_tool_ttl_seconds:
        return project_snapshot(task, "running", f"{task.name} 正在处理", fresh_pending_tool)

    last_activity = task.last_activity_at
    if resolved_at and resolved_at > last_activity:
        last_activity = resolved_at
    if (now - last_activity).total_seconds() <= config.activity_ttl_seconds:
        return project_snapshot(task, "running", f"{task.name} 正在处理", last_activity)
    return None


def project_snapshot(
    task: RolloutTask,
    state: str,
    message: str,
    evidence_at: datetime,
) -> dict[str, Any]:
    return {
        "id": f"{task.session_id}:{task.turn_id}",
        "sessionId": task.session_id,
        "turnId": task.turn_id,
        "name": task.name,
        "state": state,
        "message": message,
        "updatedAt": format_timestamp(evidence_at),
    }


def provisional_projects(
    observations: list[Observation],
    rollout_task_keys: set[tuple[str, str]],
    rollout_session_ids: set[str],
    now: datetime,
    config: EngineConfig,
) -> list[dict[str, Any]]:
    grouped: dict[tuple[str, Optional[str]], list[Observation]] = {}
    for observation in observations:
        if observation.event == "clear_manual":
            continue
        if observation.turn_id:
            if (observation.session_id, observation.turn_id) in rollout_task_keys:
                continue
        elif observation.session_id in rollout_session_ids:
            continue
        grouped.setdefault((observation.session_id, observation.turn_id), []).append(observation)

    projects: list[dict[str, Any]] = []
    for (session_id, turn_id), session_observations in grouped.items():
        latest = max(session_observations, key=lambda item: (item.observed_at, item.sequence))
        started = latest_observation(session_observations, {"task_started", "user_action_resolved"})
        waiting = latest_observation(session_observations, {"user_action_opened"})
        stopped = latest_observation(session_observations, {"task_completed", "task_cancelled"})
        latest_open_at = max(
            [item.observed_at for item in (started, waiting) if item is not None],
            default=None,
        )
        if latest_open_at is None or (stopped and stopped.observed_at >= latest_open_at):
            continue

        name = latest.project_name or "Codex"
        if waiting and (started is None or waiting.observed_at > started.observed_at):
            if (now - waiting.observed_at).total_seconds() <= config.waiting_action_ttl_seconds:
                projects.append(
                    {
                        "id": f"{session_id}:{turn_id or 'provisional'}",
                        "sessionId": session_id,
                        "turnId": turn_id,
                        "name": name,
                        "state": "waiting",
                        "message": waiting.message or f"{name} 等待你操作",
                        "updatedAt": format_timestamp(waiting.observed_at),
                    }
                )
            continue

        if started and (now - started.observed_at).total_seconds() <= config.provisional_hook_ttl_seconds:
            projects.append(
                {
                    "id": f"{session_id}:{turn_id or 'provisional'}",
                    "sessionId": session_id,
                    "turnId": turn_id,
                    "name": name,
                    "state": "running",
                    "message": started.message or f"{name} 正在处理",
                    "updatedAt": format_timestamp(started.observed_at),
                }
            )
    return projects


def evaluate_status(
    sessions_dir: Path,
    events_file: Path,
    now: Optional[datetime] = None,
    config: Optional[EngineConfig] = None,
) -> dict[str, Any]:
    current_time = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)
    current_config = config or EngineConfig()
    observations = load_observations(events_file, current_time, current_config)
    rollout_tasks = scan_sessions(sessions_dir, current_time, current_config)

    projects: list[dict[str, Any]] = []
    for task in rollout_tasks:
        project = classify_task(task, observations, current_time, current_config)
        if project:
            projects.append(project)

    rollout_task_keys = {(task.session_id, task.turn_id) for task in rollout_tasks}
    rollout_session_ids = {task.session_id for task in rollout_tasks}
    projects.extend(
        provisional_projects(
            observations,
            rollout_task_keys,
            rollout_session_ids,
            current_time,
            current_config,
        )
    )
    deduplicated = {project["id"]: project for project in projects}
    projects = sorted(deduplicated.values(), key=lambda item: (item["name"], item["id"]))

    waiting = next((project for project in projects if project["state"] == "waiting"), None)
    if waiting:
        state = "waiting"
        message = waiting["message"]
    elif projects:
        state = "working"
        message = projects[0]["message"] if len(projects) == 1 else f"{len(projects)} 个项目正在运行"
    else:
        state = "idle"
        message = "没有项目在运行"

    return {
        "schemaVersion": 2,
        "state": state,
        "message": message,
        "updatedAt": format_timestamp(current_time),
        "projects": projects,
    }


def write_status(status_file: Path, status: dict[str, Any]) -> None:
    status_file.parent.mkdir(parents=True, exist_ok=True)
    temporary = status_file.with_suffix(status_file.suffix + ".tmp")
    temporary.write_text(json.dumps(status, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(temporary, status_file)


def append_observation(
    events_file: Path,
    event: str,
    session_id: str,
    turn_id: Optional[str],
    action_id: Optional[str],
    project_name: str,
    message: str,
    observed_at: Optional[datetime] = None,
) -> None:
    events_file.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": 1,
        "event": event,
        "observedAt": format_timestamp(observed_at or datetime.now(timezone.utc)),
        "sessionId": session_id,
        "turnId": turn_id,
        "actionId": action_id,
        "projectName": project_name,
        "message": message,
    }
    with events_file.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(payload, ensure_ascii=False, separators=(",", ":")) + "\n")


@contextmanager
def file_lock(lock_file: Path):
    lock_file.parent.mkdir(parents=True, exist_ok=True)
    with lock_file.open("a", encoding="utf-8") as handle:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


def config_from_environment() -> EngineConfig:
    return EngineConfig(
        scan_days=float(os.environ.get("CODEX_STATUS_SCAN_DAYS", "3")),
        activity_ttl_seconds=float(os.environ.get("CODEX_STATUS_ACTIVITY_TTL_SECONDS", "120")),
        provisional_hook_ttl_seconds=float(os.environ.get("CODEX_STATUS_HOOK_TTL_SECONDS", "30")),
        pending_tool_ttl_seconds=float(os.environ.get("CODEX_STATUS_PENDING_TOOL_TTL_SECONDS", "1800")),
        waiting_action_ttl_seconds=float(os.environ.get("CODEX_STATUS_WAITING_TTL_SECONDS", "43200")),
        observation_days=float(os.environ.get("CODEX_STATUS_OBSERVATION_DAYS", "3")),
    )


def add_common_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--status-file", required=True, type=Path)
    parser.add_argument("--events-file", required=True, type=Path)
    parser.add_argument("--sessions-dir", required=True, type=Path)
    parser.add_argument("--lock-file", required=True, type=Path)
    parser.add_argument("--debug", action="store_true")


def main() -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    sync_parser = subparsers.add_parser("sync")
    add_common_arguments(sync_parser)
    record_parser = subparsers.add_parser("record")
    add_common_arguments(record_parser)
    record_parser.add_argument("--event", required=True)
    record_parser.add_argument("--session-id", required=True)
    record_parser.add_argument("--turn-id")
    record_parser.add_argument("--action-id")
    record_parser.add_argument("--project-name", default="Codex")
    record_parser.add_argument("--message", default="")
    args = parser.parse_args()
    config = config_from_environment()

    with file_lock(args.lock_file):
        if args.command == "record":
            append_observation(
                args.events_file,
                args.event,
                args.session_id,
                args.turn_id,
                args.action_id,
                args.project_name,
                args.message,
            )
        status = evaluate_status(args.sessions_dir, args.events_file, config=config)
        write_status(args.status_file, status)

    if args.debug:
        for project in status["projects"]:
            print(json.dumps({key: project.get(key) for key in ("id", "name", "state", "updatedAt")}, ensure_ascii=False))
    print(f"Codex status sync: {status['state']} ({len(status['projects'])} projects)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
