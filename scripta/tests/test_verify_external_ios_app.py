#!/usr/bin/env python3
"""Unit tests for scripta/verify-external-ios-app (no Simulator or Xcode required)."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, Dict


REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripta" / "verify-external-ios-app"
SCAFFOLD_SCRIPT = REPO_ROOT / "scripta" / "scaffold-ios-app"


def load_verify_module() -> Any:
    loader = importlib.machinery.SourceFileLoader("verify_external_ios_app", str(SCRIPT_PATH))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[loader.name] = module
    spec.loader.exec_module(module)
    return module


VERIFY = load_verify_module()


def make_valid_report(
    *,
    pid: int = 1234,
    nonce: str = "abc-r1",
    bundle_id: str = "com.acme.orbit-counter.verify",
    count: int = 1,
    topics: list[str] | None = None,
    phase: str = "active",
    last_error: str = "",
) -> Dict[str, Any]:
    return {
        "done": True,
        "pid": pid,
        "launchNonce": nonce,
        "bundleId": bundle_id,
        "faberBundleId": bundle_id,
        "phase": phase,
        "phaseDeliveryCount": 1,
        "isLifecycleSubscribed": True,
        "count": count,
        "lastError": last_error,
        "invalidationCount": 2,
        "lastInvalidationTopic": (topics or ["phase", "count"])[-1],
        "observedTopics": topics if topics is not None else ["phase", "count"],
    }


class VerifyExternalIOSAppTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-verify-ext-ios-"))

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _scaffold(self, out_dir: Path, *, apple_path: str = "../../deps/apple") -> str:
        res = subprocess.run(
            [
                sys.executable,
                str(SCAFFOLD_SCRIPT),
                "--out",
                str(out_dir),
                "--name",
                "Orbit Counter",
                "--route-namespace",
                "@acme/orbit-counter",
                "--bundle-id",
                "com.acme.orbit-counter.verify",
                "--apple-path",
                apple_path,
                "--format",
                "json",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        return json.loads(res.stdout)["swiftName"]

    def test_validate_distinct_identity_and_outside_checkout(self) -> None:
        VERIFY.validate_distinct_identity("@acme/orbit-counter", "com.acme.orbit-counter.verify")
        for bad_ns in ("@faberlang/hello-ios", "@acme/hello-ios", "@faberlang/apple"):
            with self.assertRaises(VERIFY.VerifyError):
                VERIFY.validate_distinct_identity(bad_ns, "com.acme.ok")
        for bad_bid in ("org.faberlang.hello-ios", "com.acme.hello-ios.test", "com.acme.HelloIOS"):
            with self.assertRaises(VERIFY.VerifyError):
                VERIFY.validate_distinct_identity("@acme/ok", bad_bid)

        VERIFY.ensure_outside_checkout(self.tmp, REPO_ROOT, label="workdir")
        with self.assertRaises(VERIFY.VerifyError):
            VERIFY.ensure_outside_checkout(REPO_ROOT / "scripta", REPO_ROOT, label="workdir")

    def test_parse_faber_test_summary(self) -> None:
        parsed = VERIFY.parse_faber_test_summary(
            "ok   src/main.fab::test::one (3 ms)\n"
            "test result: ok. 5 passed; 0 failed; 0 blocked; 0 skipped\n"
        )
        self.assertEqual(parsed, {"passed": 5, "failed": 0, "blocked": 0, "skipped": 0})

        for bad in (
            "no summary here",
            "test result: ok. 0 passed; 0 failed; 0 blocked; 0 skipped",
            "test result: ok. 4 passed; 1 failed; 0 blocked; 0 skipped",
            "test result: ok. 4 passed; 0 failed; 1 blocked; 0 skipped",
            "test result: ok. 4 passed; 0 failed; 0 blocked; 1 skipped",
        ):
            with self.assertRaises(VERIFY.VerifyError):
                VERIFY.parse_faber_test_summary(bad)

    def test_audit_passes_clean_scaffold_and_catches_leaks(self) -> None:
        app_dir = self.tmp / "apps" / "Orbit Counter"
        self._scaffold(app_dir)
        host_libs = VERIFY.collect_host_library_filenames(REPO_ROOT)

        result = VERIFY.audit_generated_tree(
            app_dir,
            REPO_ROOT,
            expect_generated_swift=False,
            host_library_names=host_libs,
            expected_bundle_id="com.acme.orbit-counter.verify",
            expected_route_namespace="@acme/orbit-counter",
            expected_dep_marker='path: "../../deps/apple"',
        )
        self.assertGreater(result["scanned_files"], 0)

        # Pre-existing GeneratedFaber.swift before emit is rejected.
        gen_file = app_dir / "host" / "GeneratedFaber.swift"
        gen_file.write_text("// stale\n", encoding="utf-8")
        with self.assertRaisesRegex(VERIFY.VerifyError, "pre-existing generated Swift"):
            VERIFY.audit_generated_tree(
                app_dir,
                REPO_ROOT,
                expect_generated_swift=False,
                host_library_names=host_libs,
                expected_bundle_id="com.acme.orbit-counter.verify",
                expected_route_namespace="@acme/orbit-counter",
                expected_dep_marker='path: "../../deps/apple"',
            )
        gen_file.unlink()

        # Copied host library file is rejected.
        copied_host = app_dir / "host" / "FaberAppleHost.swift"
        copied_host.write_text("// copied\n", encoding="utf-8")
        with self.assertRaisesRegex(VERIFY.VerifyError, "copied host library file"):
            VERIFY.audit_generated_tree(
                app_dir,
                REPO_ROOT,
                expect_generated_swift=False,
                host_library_names=host_libs,
                expected_bundle_id="com.acme.orbit-counter.verify",
                expected_route_namespace="@acme/orbit-counter",
                expected_dep_marker='path: "../../deps/apple"',
            )
        copied_host.unlink()

        # Reference checkout path leak is rejected.
        leak = app_dir / "notes.txt"
        leak.write_text(f"path={REPO_ROOT.resolve()}\n", encoding="utf-8")
        with self.assertRaisesRegex(VERIFY.VerifyError, "reference checkout path"):
            VERIFY.audit_generated_tree(
                app_dir,
                REPO_ROOT,
                expect_generated_swift=False,
                host_library_names=host_libs,
                expected_bundle_id="com.acme.orbit-counter.verify",
                expected_route_namespace="@acme/orbit-counter",
                expected_dep_marker='path: "../../deps/apple"',
            )
        leak.unlink()

        # Leftover hello-ios identity is rejected.
        leftover = app_dir / "notes.txt"
        leftover.write_text("route=@faberlang/hello-ios\n", encoding="utf-8")
        with self.assertRaisesRegex(VERIFY.VerifyError, "leftover identity token"):
            VERIFY.audit_generated_tree(
                app_dir,
                REPO_ROOT,
                expect_generated_swift=False,
                host_library_names=host_libs,
                expected_bundle_id="com.acme.orbit-counter.verify",
                expected_route_namespace="@acme/orbit-counter",
                expected_dep_marker='path: "../../deps/apple"',
            )

    def test_attach_probe_and_faber_only_round2_edit(self) -> None:
        app_dir = self.tmp / "apps" / "Orbit Counter"
        swift_name = self._scaffold(app_dir)
        project_before = VERIFY.sha256_file(app_dir / "host" / "project.yml")
        store_before = VERIFY.sha256_file(app_dir / "host" / f"{swift_name}Store.swift")

        VERIFY.attach_verify_probe(app_dir, swift_name)
        self.assertEqual(VERIFY.sha256_file(app_dir / "host" / "project.yml"), project_before)
        self.assertEqual(VERIFY.sha256_file(app_dir / "host" / f"{swift_name}Store.swift"), store_before)
        self.assertTrue((app_dir / "host" / "VerifyProbe.swift").is_file())

        baseline = VERIFY.snapshot_protected_files(app_dir, swift_name)
        edit_info = VERIFY.apply_faber_round2_edit(app_dir / "src" / "main.fab")
        self.assertNotEqual(edit_info["sha256_before"], edit_info["sha256_after"])
        VERIFY.assert_snapshots_equal(
            baseline,
            VERIFY.snapshot_protected_files(app_dir, swift_name),
            label="round2",
        )
        updated_fab = (app_dir / "src" / "main.fab").read_text(encoding="utf-8")
        self.assertIn("state.count + 7", updated_fab)
        self.assertIn('apple.notify_ui("count-v2")', updated_fab)
        self.assertIn("assert twice.count ≡ 14", updated_fab)
        self.assertIn("assert updated.count ≡ 7", updated_fab)

    def test_verify_round_report(self) -> None:
        r1 = make_valid_report(count=1, topics=["phase", "count"])
        VERIFY.verify_round_report(
            r1,
            expected_pid=1234,
            expected_nonce="abc-r1",
            expected_bundle_id="com.acme.orbit-counter.verify",
            expected_count=1,
            expected_topic="count",
            label="round1",
        )

        r2 = make_valid_report(pid=2345, nonce="abc-r2", count=7, topics=["phase", "count-v2"])
        VERIFY.verify_round_report(
            r2,
            expected_pid=2345,
            expected_nonce="abc-r2",
            expected_bundle_id="com.acme.orbit-counter.verify",
            expected_count=7,
            expected_topic="count-v2",
            forbidden_topic="count",
            label="round2",
        )

        with self.assertRaisesRegex(VERIFY.VerifyError, "stale topic"):
            VERIFY.verify_round_report(
                make_valid_report(pid=2345, nonce="abc-r2", count=7, topics=["phase", "count", "count-v2"]),
                expected_pid=2345,
                expected_nonce="abc-r2",
                expected_bundle_id="com.acme.orbit-counter.verify",
                expected_count=7,
                expected_topic="count-v2",
                forbidden_topic="count",
                label="round2",
            )

        with self.assertRaisesRegex(VERIFY.VerifyError, "expected Faber count=7"):
            VERIFY.verify_round_report(
                make_valid_report(pid=2345, nonce="abc-r2", count=1, topics=["phase", "count-v2"]),
                expected_pid=2345,
                expected_nonce="abc-r2",
                expected_bundle_id="com.acme.orbit-counter.verify",
                expected_count=7,
                expected_topic="count-v2",
                label="round2",
            )

    def test_verify_isolated_clone_rejects_remote_and_alternates(self) -> None:
        clone_dir = self.tmp / "apple"
        (clone_dir / ".git" / "objects" / "info").mkdir(parents=True)
        (clone_dir / ".git" / "config").write_text("[core]\n\tbare = false\n", encoding="utf-8")
        VERIFY.verify_isolated_clone_has_no_source_refs(clone_dir, REPO_ROOT)

        alt = clone_dir / ".git" / "objects" / "info" / "alternates"
        alt.write_text("/some/other/objects\n", encoding="utf-8")
        with self.assertRaisesRegex(VERIFY.VerifyError, "alternates"):
            VERIFY.verify_isolated_clone_has_no_source_refs(clone_dir, REPO_ROOT)
        alt.unlink()

        (clone_dir / ".git" / "config").write_text(
            f'[remote "origin"]\n\turl = {REPO_ROOT}\n', encoding="utf-8"
        )
        with self.assertRaisesRegex(VERIFY.VerifyError, "source checkout"):
            VERIFY.verify_isolated_clone_has_no_source_refs(clone_dir, REPO_ROOT)

    def test_cli_rejects_conflicting_dependency_flags(self) -> None:
        res1 = subprocess.run(
            [
                sys.executable,
                str(SCRIPT_PATH),
                "--apple-url",
                "https://github.com/faberlang/apple.git",
                "--apple-branch",
                "main",
                "--source-ref",
                "HEAD",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res1.returncode, 2)
        self.assertIn("--source-ref cannot be combined with --apple-url", res1.stderr)

        res2 = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--apple-branch", "main"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res2.returncode, 2)
        self.assertIn("require --apple-url", res2.stderr)

        res3 = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--bundle-id", "org.faberlang.hello-ios.dup"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res3.returncode, 2)
        self.assertIn("distinct from hello-ios", res3.stderr)


if __name__ == "__main__":
    unittest.main()
