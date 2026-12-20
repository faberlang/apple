#!/usr/bin/env python3
"""Fixture and unit tests for scripta/smoke-hello-ios-simulator (no Simulator required)."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, Dict


ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT_PATH = ROOT / "scripta" / "smoke-hello-ios-simulator"


def load_smoke_module() -> Any:
    loader = importlib.machinery.SourceFileLoader("smoke_hello_ios_simulator", str(SCRIPT_PATH))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[loader.name] = module
    spec.loader.exec_module(module)
    return module


SMOKE = load_smoke_module()


def make_active_snap(
    *,
    tick: int = 1,
    gen: int = 1,
    started: list[str] | None = None,
    stopped: list[str] | None = None,
    active_timers: list[str] | None = None,
    max_concurrent: int = 1,
    invalidation_count: int = 1,
) -> Dict[str, Any]:
    name = f"heartbeat-{gen}"
    started_list = started if started is not None else [f"heartbeat-{i}" for i in range(1, gen + 1)]
    stopped_list = stopped if stopped is not None else [f"heartbeat-{i}" for i in range(1, gen)]
    active_list = active_timers if active_timers is not None else [name]
    return {
        "phase": "active",
        "timerRunning": True,
        "timerGeneration": gen,
        "activeTimerName": name,
        "tickCount": tick,
        "invalidationCount": invalidation_count,
        "timerEvents": {
            "startCount": len(started_list),
            "stopCount": len(stopped_list),
            "activeTimers": active_list,
            "maxConcurrentTimers": max_concurrent,
            "startedNames": started_list,
            "stoppedNames": stopped_list,
        },
    }


def make_bg_snap(
    *,
    tick: int = 2,
    gen: int = 1,
    started: list[str] | None = None,
    stopped: list[str] | None = None,
    active_timers: list[str] | None = None,
    max_concurrent: int = 1,
) -> Dict[str, Any]:
    started_list = started if started is not None else [f"heartbeat-{i}" for i in range(1, gen + 1)]
    stopped_list = stopped if stopped is not None else list(started_list)
    active_list = active_timers if active_timers is not None else []
    return {
        "phase": "background",
        "timerRunning": False,
        "timerGeneration": gen,
        "activeTimerName": "",
        "tickCount": tick,
        "timerEvents": {
            "startCount": len(started_list),
            "stopCount": len(stopped_list),
            "activeTimers": active_list,
            "maxConcurrentTimers": max_concurrent,
            "startedNames": started_list,
            "stoppedNames": stopped_list,
        },
    }


class TestSmokeValidation(unittest.TestCase):
    def test_validate_bundle_id(self) -> None:
        self.assertEqual(
            SMOKE.validate_bundle_id("org.faberlang.hello-ios.smoke"),
            "org.faberlang.hello-ios.smoke",
        )
        for bad in ("", "nodot", "org.faber/bad", "org..bad", "bad id"):
            with self.assertRaises(ValueError):
                SMOKE.validate_bundle_id(bad)

    def test_parse_positive_timeout(self) -> None:
        self.assertEqual(SMOKE.parse_positive_timeout("15", "--tick-timeout"), 15.0)
        self.assertEqual(SMOKE.parse_positive_timeout("0.25", "--poll-interval"), 0.25)
        for bad in ("0", "-1", "nan", "inf", "abc"):
            with self.assertRaises(ValueError):
                SMOKE.parse_positive_timeout(bad, "--tick-timeout")

    def test_validate_container_child_accepts_safe_and_rejects_escape(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            container = Path(tmp) / "container"
            container.mkdir()
            child = SMOKE.validate_container_child(
                container, ("Library", "Application Support", "org.faberlang.hello-ios", "notes.v1")
            )
            self.assertTrue(str(child).startswith(str(container.resolve())))

            for bad_parts in (("..", "escape"), ("a/b",), ("",), (".",)):
                with self.assertRaises(SMOKE.SmokeError):
                    SMOKE.validate_container_child(container, bad_parts)

            with self.assertRaises(SMOKE.SmokeError):
                SMOKE.validate_container_child(Path("/"), ("Library",))


class TestTimerAssertions(unittest.TestCase):
    def test_single_live_timer_passes(self) -> None:
        SMOKE.assert_single_live_timer(make_active_snap(tick=2, gen=1))
        SMOKE.assert_single_live_timer(make_active_snap(tick=5, gen=2))

    def test_duplicate_timer_ownership_rejected(self) -> None:
        snap_multi_active = make_active_snap(
            gen=2,
            active_timers=["heartbeat-1", "heartbeat-2"],
            max_concurrent=2,
        )
        with self.assertRaisesRegex(SMOKE.SmokeError, "sole active timer"):
            SMOKE.assert_single_live_timer(snap_multi_active)

        snap_max_concurrent = make_active_snap(gen=2, max_concurrent=2)
        with self.assertRaisesRegex(SMOKE.SmokeError, "duplicate timer ownership"):
            SMOKE.assert_single_live_timer(snap_max_concurrent)

        snap_dup_started = make_active_snap(
            gen=1,
            started=["heartbeat-1", "heartbeat-1"],
            stopped=["heartbeat-1"],
        )
        with self.assertRaisesRegex(SMOKE.SmokeError, "duplicate timer name started"):
            SMOKE.assert_single_live_timer(snap_dup_started)

        snap_unstopped = make_active_snap(gen=2, started=["heartbeat-1", "heartbeat-2"], stopped=[])
        with self.assertRaisesRegex(SMOKE.SmokeError, "startCount == stopCount"):
            SMOKE.assert_single_live_timer(snap_unstopped)

    def test_background_timers_stopped_assertions(self) -> None:
        SMOKE.assert_background_timers_stopped(make_bg_snap(gen=1))

        still_active = make_bg_snap(gen=1, active_timers=["heartbeat-1"])
        with self.assertRaisesRegex(SMOKE.SmokeError, "still active in background"):
            SMOKE.assert_background_timers_stopped(still_active)

        unstopped = make_bg_snap(gen=1, started=["heartbeat-1"], stopped=[])
        with self.assertRaisesRegex(SMOKE.SmokeError, "all started timers stopped"):
            SMOKE.assert_background_timers_stopped(unstopped)

    def test_resumed_timer_progressed_assertions(self) -> None:
        before = make_active_snap(tick=2, gen=1, invalidation_count=2)
        resume_1 = make_active_snap(tick=2, gen=2, invalidation_count=3)
        resume_2 = make_active_snap(tick=3, gen=2, invalidation_count=4)
        SMOKE.assert_resumed_timer_progressed(before, resume_1, resume_2)

        frozen = make_active_snap(tick=2, gen=2, invalidation_count=3)
        with self.assertRaisesRegex(SMOKE.SmokeError, "did not advance after resume"):
            SMOKE.assert_resumed_timer_progressed(before, resume_1, frozen)

        reused_gen = make_active_snap(tick=3, gen=1, invalidation_count=4)
        with self.assertRaisesRegex(SMOKE.SmokeError, "timerGeneration to advance"):
            SMOKE.assert_resumed_timer_progressed(before, reused_gen, resume_2)


class TestProtectedAndByteAssertions(unittest.TestCase):
    def test_protected_error_load_assertions(self) -> None:
        good = {
            "loadState": "error",
            "isProtected": True,
            "canEdit": False,
            "loadError": "read failed: invalid utf-8",
            "dirty": False,
            "noteCount": 0,
            "notes": [],
        }
        SMOKE.assert_protected_error_load(good, label="utf8")

        for key, bad_val in (
            ("loadState", "loaded"),
            ("isProtected", False),
            ("canEdit", True),
            ("loadError", ""),
            ("dirty", True),
            ("noteCount", 1),
        ):
            mutated = dict(good)
            mutated[key] = bad_val
            with self.assertRaises(SMOKE.SmokeError):
                SMOKE.assert_protected_error_load(mutated, label=f"bad-{key}")

    def test_exact_bytes_accepts_match_and_reports_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "notes.v1"
            raw_utf8 = b"\xff\xfe\xfd"
            path.write_bytes(raw_utf8)
            info = SMOKE.assert_exact_bytes(path, raw_utf8, label="utf8")
            self.assertEqual(info["length"], 3)
            self.assertEqual(info["sha256"], SMOKE.sha256_hex(raw_utf8))

            path.write_bytes(b"overwritten")
            with self.assertRaisesRegex(SMOKE.SmokeError, "byte mismatch"):
                SMOKE.assert_exact_bytes(path, raw_utf8, label="utf8")

            missing = Path(tmp) / "missing.v1"
            with self.assertRaisesRegex(SMOKE.SmokeError, "missing on disk"):
                SMOKE.assert_exact_bytes(missing, raw_utf8, label="missing")

    def test_find_note_requires_exact_title_and_body(self) -> None:
        snap = {
            "notes": [
                {"id": 1, "title": "Welcome", "body": "Notes stored locally."},
                {"id": 2, "title": "Smoke abc", "body": "Persisted token abc"},
            ]
        }
        found = SMOKE.find_note(snap, "Smoke abc", "Persisted token abc")
        self.assertIsNotNone(found)
        assert found is not None
        self.assertEqual(found["id"], 2)
        self.assertIsNone(SMOKE.find_note(snap, "Smoke abc", "Wrong body"))


class TestCLIErrors(unittest.TestCase):
    def test_invalid_bundle_id_exits_2(self) -> None:
        rc = SMOKE.main(["--bundle-id", "not-valid"])
        self.assertEqual(rc, 2)

    def test_invalid_timeout_exits_2(self) -> None:
        rc = SMOKE.main(["--tick-timeout", "0"])
        self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
