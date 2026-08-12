import importlib.util
import json
import os
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE_PATH = ROOT / "scripts" / "codex_status_engine.py"
SPEC = importlib.util.spec_from_file_location("codex_status_engine", ENGINE_PATH)
engine = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = engine
SPEC.loader.exec_module(engine)


class StatusEngineTests(unittest.TestCase):
    now = datetime(2026, 7, 13, 5, 0, 0, tzinfo=timezone.utc)
    session_id = "11111111-1111-4111-8111-111111111111"
    turn_id = "22222222-2222-4222-8222-222222222222"

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.sessions = self.root / "sessions"
        self.events = self.root / "observations.jsonl"
        self.config = engine.EngineConfig(
            scan_days=30,
            activity_ttl_seconds=120,
            provisional_hook_ttl_seconds=30,
            pending_tool_ttl_seconds=1800,
            waiting_action_ttl_seconds=43200,
            observation_days=30,
        )

    def tearDown(self):
        self.temporary.cleanup()

    def status(self):
        return engine.evaluate_status(self.sessions, self.events, now=self.now, config=self.config)

    def write_rollout(self, items, session_id=None):
        session_id = session_id or self.session_id
        directory = self.sessions / "2026" / "07" / "13"
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / f"rollout-2026-07-13T12-00-00-{session_id}.jsonl"
        meta = self.item(
            self.now - timedelta(minutes=20),
            "session_meta",
            {"id": session_id, "session_id": session_id, "cwd": "/tmp/TestProject"},
        )
        path.write_text(
            "\n".join(json.dumps(item, separators=(",", ":")) for item in [meta] + items) + "\n",
            encoding="utf-8",
        )
        os.utime(path, (self.now.timestamp(), self.now.timestamp()))
        return path

    @staticmethod
    def item(timestamp, outer_type, payload):
        return {
            "timestamp": engine.format_timestamp(timestamp),
            "type": outer_type,
            "payload": payload,
        }

    def task_started(self, at=None, turn_id=None):
        return self.item(
            at or self.now - timedelta(seconds=10),
            "event_msg",
            {"type": "task_started", "turn_id": turn_id or self.turn_id},
        )

    def activity(self, at=None, turn_id=None):
        return self.item(
            at or self.now - timedelta(seconds=2),
            "response_item",
            {
                "type": "reasoning",
                "internal_chat_message_metadata_passthrough": {"turn_id": turn_id or self.turn_id},
            },
        )

    def turn_context(self, approvals_reviewer, at=None, turn_id=None):
        return self.item(
            at or self.now - timedelta(seconds=9),
            "turn_context",
            {
                "turn_id": turn_id or self.turn_id,
                "cwd": "/tmp/TestProject",
                "approvals_reviewer": approvals_reviewer,
            },
        )

    def terminal(self, kind="task_complete", at=None, turn_id=None):
        return self.item(
            at or self.now - timedelta(seconds=1),
            "event_msg",
            {"type": kind, "turn_id": turn_id or self.turn_id},
        )

    def function_call(self, name, call_id, at=None, turn_id=None):
        return self.item(
            at or self.now - timedelta(seconds=5),
            "response_item",
            {
                "type": "function_call",
                "name": name,
                "call_id": call_id,
                "internal_chat_message_metadata_passthrough": {"turn_id": turn_id or self.turn_id},
            },
        )

    def function_output(self, call_id, at=None, turn_id=None):
        return self.item(
            at or self.now - timedelta(seconds=3),
            "response_item",
            {
                "type": "function_call_output",
                "call_id": call_id,
                "internal_chat_message_metadata_passthrough": {"turn_id": turn_id or self.turn_id},
            },
        )

    def observe(self, event, at=None, session_id=None, turn_id=None, message=""):
        engine.append_observation(
            self.events,
            event,
            session_id or self.session_id,
            turn_id,
            None,
            "TestProject",
            message,
            observed_at=at or self.now - timedelta(seconds=1),
        )

    def test_no_task_is_green_idle(self):
        status = self.status()
        self.assertEqual(status["state"], "idle")
        self.assertEqual(status["projects"], [])

    def test_fresh_started_task_is_yellow_working(self):
        self.write_rollout([self.task_started(), self.activity()])
        status = self.status()
        self.assertEqual(status["state"], "working")
        self.assertEqual(status["projects"][0]["state"], "running")

    def test_pending_user_input_is_red_waiting(self):
        self.write_rollout(
            [self.task_started(), self.function_call("request_user_input", "call-plan")]
        )
        status = self.status()
        self.assertEqual(status["state"], "waiting")
        self.assertEqual(status["projects"][0]["state"], "waiting")

    def test_pending_permission_is_red_waiting(self):
        self.write_rollout(
            [self.task_started(), self.function_call("request_permissions", "call-permission")]
        )
        self.assertEqual(self.status()["state"], "waiting")

    def test_completed_answer_is_green_even_if_it_contains_a_question(self):
        question_message = self.item(
            self.now - timedelta(seconds=2),
            "response_item",
            {
                "type": "message",
                "content": "还需要继续吗？",
                "internal_chat_message_metadata_passthrough": {"turn_id": self.turn_id},
            },
        )
        self.write_rollout([self.task_started(), question_message, self.terminal()])
        self.assertEqual(self.status()["state"], "idle")

    def test_yellow_task_turns_green_after_task_complete(self):
        path = self.write_rollout([self.task_started(), self.activity()])
        self.assertEqual(self.status()["state"], "working")
        with path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(self.terminal(), separators=(",", ":")) + "\n")
        os.utime(path, (self.now.timestamp(), self.now.timestamp()))
        self.assertEqual(self.status()["state"], "idle")

    def test_red_returns_yellow_after_matching_output(self):
        self.write_rollout(
            [
                self.task_started(),
                self.function_call("request_user_input", "call-plan"),
                self.function_output("call-plan"),
                self.activity(at=self.now - timedelta(seconds=1)),
            ]
        )
        self.assertEqual(self.status()["state"], "working")

    def test_unrelated_tool_output_does_not_resolve_pending_user_input(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(seconds=20)),
                self.function_call(
                    "request_user_input",
                    "call-plan",
                    at=self.now - timedelta(seconds=10),
                ),
                self.function_call(
                    "exec_command",
                    "call-command",
                    at=self.now - timedelta(seconds=9),
                ),
                self.function_output(
                    "call-command",
                    at=self.now - timedelta(seconds=2),
                ),
            ]
        )
        self.assertEqual(self.status()["state"], "waiting")

    def test_permission_hook_returns_yellow_when_approved_tool_produces_output(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(seconds=20)),
                self.function_call("exec_command", "call-command", at=self.now - timedelta(seconds=10)),
                self.function_output("call-command", at=self.now - timedelta(seconds=2)),
            ]
        )
        self.observe(
            "user_action_opened",
            at=self.now - timedelta(seconds=6),
            message="等待审批",
        )
        self.assertEqual(self.status()["state"], "working")

    def test_auto_review_permission_hook_stays_yellow_before_tool_output(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(seconds=20)),
                self.turn_context("auto_review", at=self.now - timedelta(seconds=19)),
                self.function_call("exec_command", "call-command", at=self.now - timedelta(seconds=5)),
            ]
        )
        self.observe(
            "user_action_opened",
            at=self.now - timedelta(seconds=4),
            turn_id=self.turn_id,
            message="等待审批",
        )
        self.assertEqual(self.status()["state"], "working")

    def test_auto_review_structured_permission_request_stays_yellow(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(seconds=20)),
                self.turn_context("auto_review", at=self.now - timedelta(seconds=19)),
                self.function_call(
                    "request_permissions",
                    "call-permission",
                    at=self.now - timedelta(seconds=5),
                ),
            ]
        )
        status = self.status()
        self.assertEqual(status["state"], "working")
        self.assertEqual(status["projects"][0]["state"], "running")

    def test_manual_permission_hook_remains_red_before_tool_output(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(seconds=20)),
                self.turn_context("user", at=self.now - timedelta(seconds=19)),
                self.function_call("exec_command", "call-command", at=self.now - timedelta(seconds=5)),
            ]
        )
        self.observe(
            "user_action_opened",
            at=self.now - timedelta(seconds=4),
            turn_id=self.turn_id,
            message="等待审批",
        )
        self.assertEqual(self.status()["state"], "waiting")

    def test_auto_review_does_not_hide_structured_user_input(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(seconds=20)),
                self.turn_context("auto_review", at=self.now - timedelta(seconds=19)),
                self.function_call(
                    "request_user_input",
                    "call-plan",
                    at=self.now - timedelta(seconds=5),
                ),
            ]
        )
        self.assertEqual(self.status()["state"], "waiting")

    def test_red_returns_green_when_stop_hook_ends_turn(self):
        self.write_rollout(
            [self.task_started(), self.function_call("request_permissions", "call-permission")]
        )
        self.assertEqual(self.status()["state"], "waiting")
        self.observe("task_completed", at=self.now)
        self.assertEqual(self.status()["state"], "idle")

    def test_stop_hook_prevents_unflushed_rollout_from_reappearing_yellow(self):
        self.write_rollout([self.task_started(), self.activity()])
        self.observe("task_completed", at=self.now)
        self.assertEqual(self.status()["state"], "idle")

    def test_terminal_rollout_prevents_old_waiting_hook_from_reappearing_red(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(minutes=10)),
                self.activity(at=self.now - timedelta(minutes=9)),
                self.terminal(at=self.now - timedelta(minutes=8)),
            ]
        )
        self.observe(
            "user_action_opened",
            at=self.now - timedelta(minutes=9),
            turn_id=self.turn_id,
            message="等待审批",
        )
        self.assertEqual(self.status()["state"], "idle")

    def test_terminal_old_turn_does_not_hide_new_provisional_waiting_turn(self):
        new_turn_id = "55555555-5555-4555-8555-555555555555"
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(minutes=10)),
                self.terminal(at=self.now - timedelta(minutes=9)),
            ]
        )
        self.observe(
            "task_started",
            at=self.now - timedelta(seconds=10),
            turn_id=new_turn_id,
        )
        self.observe(
            "user_action_opened",
            at=self.now - timedelta(seconds=5),
            turn_id=new_turn_id,
            message="等待审批",
        )
        status = self.status()
        self.assertEqual(status["state"], "waiting")
        self.assertEqual(status["projects"][0]["turnId"], new_turn_id)

    def test_rollout_task_and_matching_hook_produce_one_project(self):
        self.write_rollout([self.task_started(), self.activity()])
        self.observe(
            "task_started",
            at=self.now - timedelta(seconds=9),
            turn_id=self.turn_id,
        )
        status = self.status()
        self.assertEqual(status["state"], "working")
        self.assertEqual(len(status["projects"]), 1)

    def test_turn_aborted_is_terminal_green(self):
        self.write_rollout([self.task_started(), self.terminal("turn_aborted")])
        self.assertEqual(self.status()["state"], "idle")

    def test_stale_unmatched_task_is_cleaned_to_green(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(minutes=10)),
                self.activity(at=self.now - timedelta(minutes=9)),
            ]
        )
        self.assertEqual(self.status()["state"], "idle")

    def test_manual_heartbeat_keeps_long_running_task_yellow(self):
        manual_session = "manual:long-running"
        self.observe("task_started", at=self.now - timedelta(minutes=3), session_id=manual_session)
        self.observe("task_started", at=self.now - timedelta(seconds=12), session_id=manual_session)

        status = self.status()

        self.assertEqual(status["state"], "working")
        self.assertEqual(status["projects"][0]["sessionId"], manual_session)

    def test_pending_non_user_tool_keeps_task_yellow(self):
        self.write_rollout(
            [
                self.task_started(at=self.now - timedelta(minutes=10)),
                self.function_call("exec_command", "call-command", at=self.now - timedelta(minutes=5)),
            ]
        )
        self.assertEqual(self.status()["state"], "working")

    def test_waiting_has_priority_over_another_running_task(self):
        second_session = "33333333-3333-4333-8333-333333333333"
        second_turn = "44444444-4444-4444-8444-444444444444"
        self.write_rollout([self.task_started(), self.activity()])
        self.write_rollout(
            [
                self.task_started(turn_id=second_turn),
                self.function_call(
                    "request_user_input",
                    "call-second",
                    turn_id=second_turn,
                ),
            ],
            session_id=second_session,
        )
        status = self.status()
        self.assertEqual(status["state"], "waiting")
        self.assertEqual(len(status["projects"]), 2)


if __name__ == "__main__":
    unittest.main()
