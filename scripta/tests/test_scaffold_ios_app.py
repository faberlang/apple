#!/usr/bin/env python3
"""Unit tests for scripta/scaffold-ios-app (no Simulator or Xcode required)."""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib
import unittest
from pathlib import Path
from typing import Dict, List, Tuple


REPO_ROOT = Path(__file__).resolve().parents[2]
SCAFFOLD = REPO_ROOT / "scripta" / "scaffold-ios-app"


def run_scaffold(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCAFFOLD), *args],
        capture_output=True,
        text=True,
        check=False,
    )


def snapshot_tree(root: Path) -> Dict[str, Tuple[bytes, bool]]:
    """Return {relative_posix_path: (content_bytes, is_executable)} for all files."""
    entries: Dict[str, Tuple[bytes, bool]] = {}
    for path in sorted(root.rglob("*")):
        if path.is_dir():
            continue
        rel = path.relative_to(root).as_posix()
        mode = path.stat().st_mode
        entries[rel] = (path.read_bytes(), bool(mode & stat.S_IXUSR))
    return entries


class ScaffoldIOSAppTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-scaffold-ios-"))

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_distinct_names_and_ids_with_url_and_path_deps(self) -> None:
        out_a = self.tmp / "app-a"
        res_a = run_scaffold(
            "--out",
            str(out_a),
            "--name",
            "Trail Log",
            "--route-namespace",
            "@example/trail-log",
            "--bundle-id",
            "com.example.trail-log",
            "--apple-url",
            "https://github.com/faberlang/apple.git",
            "--apple-branch",
            "main",
            "--format",
            "json",
        )
        self.assertEqual(res_a.returncode, 0, msg=res_a.stderr)
        report_a = json.loads(res_a.stdout)
        self.assertEqual(report_a["swiftName"], "TrailLog")
        self.assertEqual(report_a["packageName"], "trail-log")
        self.assertEqual(report_a["bundleIdPrefix"], "com.example")
        self.assertEqual(
            report_a["appleDependency"],
            {
                "kind": "url",
                "url": "https://github.com/faberlang/apple.git",
                "branch": "main",
            },
        )

        # Verify faber.toml parses cleanly and carries English edition/locale & routes.
        toml_a = tomllib.loads((out_a / "faber.toml").read_text(encoding="utf-8"))
        self.assertEqual(toml_a["package"]["name"], "trail-log")
        self.assertEqual(toml_a["package"]["edition"], "balbus")
        self.assertEqual(toml_a["locale"]["locale"], "en")
        self.assertEqual(toml_a["routes"]["apple"], "@faberlang/apple")
        self.assertEqual(toml_a["routes"]["app"], "@example/trail-log")

        # Verify second app with distinct identity, explicit --package, and relative --apple-path.
        out_b = self.tmp / "app-b"
        res_b = run_scaffold(
            "--out",
            str(out_b),
            "--name",
            "Beacon Grid",
            "--route-namespace",
            "@acme.dev/beacon",
            "--package",
            "beacon-core",
            "--bundle-id",
            "dev.acme.beacon-grid",
            "--apple-path",
            "../../apple",
            "--format",
            "json",
        )
        self.assertEqual(res_b.returncode, 0, msg=res_b.stderr)
        report_b = json.loads(res_b.stdout)
        self.assertEqual(report_b["swiftName"], "BeaconGrid")
        self.assertEqual(report_b["packageName"], "beacon-core")
        self.assertEqual(report_b["bundleIdPrefix"], "dev.acme")
        self.assertTrue((out_b / "host" / "BeaconGridApp.swift").is_file())
        self.assertTrue((out_b / "host" / "BeaconGridStore.swift").is_file())

        toml_b = tomllib.loads((out_b / "faber.toml").read_text(encoding="utf-8"))
        self.assertEqual(toml_b["package"]["name"], "beacon-core")
        self.assertEqual(toml_b["routes"]["app"], "@acme.dev/beacon")

        spec_b = (out_b / "host" / "project.yml").read_text(encoding="utf-8")
        self.assertIn('path: "../../apple"', spec_b)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER: "dev.acme.beacon-grid"', spec_b)
        self.assertIn("name: BeaconGrid", spec_b)

        # Ensure generated trees carry no cross-contamination.
        self.assertNotIn("TrailLog", spec_b)
        self.assertNotIn("com.example", spec_b)

    def test_identifier_sanitization(self) -> None:
        cases = [
            ("Hello iOS", "HelloIOS"),
            ("my-app_v2", "MyAppV2"),
            ("2FA Helper", "App2FAHelper"),
            ("Café Notes", "CafeNotes"),
            ("Self", "SelfApp"),
            ("Type", "TypeApp"),
            ("  Field   Pulse  ", "FieldPulse"),
        ]
        for idx, (display, expected_swift) in enumerate(cases):
            with self.subTest(display=display):
                out_dir = self.tmp / f"ident-{idx}"
                res = run_scaffold(
                    "--out",
                    str(out_dir),
                    "--name",
                    display,
                    "--route-namespace",
                    "@example/demo",
                    "--bundle-id",
                    "com.example.demo",
                    "--apple-url",
                    "https://github.com/faberlang/apple.git",
                    "--apple-revision",
                    "9bd5ff3",
                    "--format",
                    "json",
                )
                self.assertEqual(res.returncode, 0, msg=res.stderr)
                report = json.loads(res.stdout)
                self.assertEqual(report["swiftName"], expected_swift)
                self.assertTrue((out_dir / "host" / f"{expected_swift}App.swift").is_file())
                self.assertTrue((out_dir / "host" / f"{expected_swift}Store.swift").is_file())

    def test_destination_with_spaces_and_special_display_name(self) -> None:
        out_dir = self.tmp / "My Space App" / "Nested Folder"
        res = run_scaffold(
            "--out",
            str(out_dir),
            "--name",
            'O\'Brien "Notes": #1',
            "--route-namespace",
            "@example/obrien-notes",
            "--bundle-id",
            "com.example.obrien-notes",
            "--apple-url",
            "git@github.com:faberlang/apple.git",
            "--apple-from",
            "0.1.0",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)

        build_script = out_dir / "scripta" / "build"
        self.assertTrue(build_script.is_file())
        self.assertTrue(bool(build_script.stat().st_mode & stat.S_IXUSR))

        spec = (out_dir / "host" / "project.yml").read_text(encoding="utf-8")
        self.assertIn(
            'INFOPLIST_KEY_CFBundleDisplayName: "O\'Brien \\"Notes\\": #1"',
            spec,
        )
        self.assertIn('url: "git@github.com:faberlang/apple.git"', spec)
        self.assertIn('from: "0.1.0"', spec)

        app_swift = (out_dir / "host" / "OBrienNotes1App.swift").read_text(encoding="utf-8")
        self.assertIn('.navigationTitle("O\'Brien \\"Notes\\": #1")', app_swift)

    def test_invariants_no_signing_defaults_no_abs_paths_no_metal_req_no_fieldpulse(self) -> None:
        out_dir = self.tmp / "minimal"
        res = run_scaffold(
            "--out",
            str(out_dir),
            "--name",
            "Pulse Minimal",
            "--route-namespace",
            "@example/pulse-minimal",
            "--bundle-id",
            "com.example.pulse-minimal",
            "--apple-url",
            "https://github.com/faberlang/apple.git",
            "--apple-branch",
            "main",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)

        spec = (out_dir / "host" / "project.yml").read_text(encoding="utf-8")
        # Both SwiftPM products resolved by dependency.
        self.assertIn("product: FaberRuntime", spec)
        self.assertIn("product: FaberApple", spec)
        # Swift 6 + iOS 18+.
        self.assertIn('SWIFT_VERSION: "6.0"', spec)
        self.assertIn('IPHONEOS_DEPLOYMENT_TARGET: "18.0"', spec)
        # No signing defaults.
        for forbidden in (
            "CODE_SIGN_STYLE",
            "DEVELOPMENT_TEAM",
            "CODE_SIGN_IDENTITY",
            "PROVISIONING_PROFILE_SPECIFIER",
        ):
            self.assertNotIn(forbidden, spec)
        # Runtime Metal excluded from default compilation.
        for excluded in ('"*.metal"', '"**/*.metal"', '"Shaders"', '"Shaders/**"'):
            self.assertIn(excluded, spec)

        # No generated Swift files checked into output.
        generated_swift = list(out_dir.rglob("Generated*.swift"))
        self.assertEqual(generated_swift, [])

        # README documents non-Resources folder reference for optional runtime Metal.
        readme = (out_dir / "README.md").read_text(encoding="utf-8")
        self.assertIn("Shaders", readme)
        self.assertIn("type: folder", readme)
        self.assertIn("buildPhase: resources", readme)
        self.assertIn("Resources/", readme)
        self.assertIn("InstallCoordination", readme)

        # README documents explicit opt-in physical device deployment using generated scheme & bundle ID.
        self.assertIn(
            "https://github.com/faberlang/apple/blob/main/docs/ios-device-deployment.md",
            readme,
        )
        self.assertIn("<APPLE_TEAM_ID>", readme)
        self.assertIn("<DEVICE_ID>", readme)
        self.assertIn("Debug-iphoneos/PulseMinimal.app", readme)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER=com.example.pulse-minimal", readme)
        self.assertIn("-allowProvisioningUpdates", readme)
        self.assertIn("xcrun devicectl device install app", readme)
        self.assertIn("xcrun devicectl device process launch", readme)

        # Default build script stays unsigned with no provisioning updates or devicectl calls.
        build_sh = (out_dir / "scripta" / "build").read_text(encoding="utf-8")
        self.assertIn("CODE_SIGNING_ALLOWED=NO", build_sh)
        self.assertIn("CODE_SIGNING_REQUIRED=NO", build_sh)
        self.assertNotIn("-allowProvisioningUpdates", build_sh)
        self.assertNotIn("DEVELOPMENT_TEAM", build_sh)
        self.assertNotIn("devicectl", build_sh)

        # No FieldPulse / hello-ios leftovers or absolute output/repo paths anywhere.
        for rel, (raw, _) in snapshot_tree(out_dir).items():
            text = raw.decode("utf-8")
            with self.subTest(file=rel):
                self.assertNotIn(str(self.tmp), text)
                self.assertNotIn(str(REPO_ROOT), text)
                self.assertNotIn("/Users/", text)
                self.assertNotIn("{{", text)
                self.assertNotIn("}}", text)
                for leftover in (
                    "notes.v1",
                    "HelloIOS",
                    "SmokeBridge",
                    "defaults_get_string",
                    "start_timer",
                    "app_support_dir",
                ):
                    self.assertNotIn(leftover, text)

        # Co-located Faber tests exist in both src/apple.fab and src/main.fab.
        self.assertIn("+++ faber test", (out_dir / "src" / "apple.fab").read_text(encoding="utf-8"))
        self.assertIn("+++ faber test", (out_dir / "src" / "main.fab").read_text(encoding="utf-8"))

        # Swift store preserves one-time install, @Observable, shared lifecycle, and removable observer.
        store_swift = (out_dir / "host" / "PulseMinimalStore.swift").read_text(encoding="utf-8")
        self.assertIn("faberInstallRoutes()", store_swift)
        self.assertIn("installFaberHost(FaberAppleHost(logSubsystem: APP_BUNDLE_ID))", store_swift)
        self.assertIn("@Observable", store_swift)
        self.assertIn("FaberAppleApp.reportLifecyclePhase", store_swift)
        self.assertIn("FaberAppleBootstrap", store_swift)
        self.assertIn("FaberAppleSession(", store_swift)
        self.assertIn("subscriptionName: LIFECYCLE_SUBSCRIPTION_NAME", store_swift)
        self.assertIn("subscribe_app_lifecycle()", store_swift)
        self.assertIn("unsubscribe_app_lifecycle()", store_swift)
        self.assertIn("try session.prepare", store_swift)
        self.assertIn("session.teardown()", store_swift)
        session = (REPO_ROOT / "Sources/FaberApple/FaberAppleSession.swift").read_text()
        self.assertIn("FaberAppleEvents.addUIInvalidationObserver", session)
        self.assertIn("FaberAppleEvents.removeUIInvalidationObserver", session)

        app_swift = (out_dir / "host" / "PulseMinimalApp.swift").read_text(encoding="utf-8")
        self.assertIn(".onChange(of: scenePhase, initial: true)", app_swift)
        self.assertIn(".faberAppleScene()", app_swift)
        self.assertIn("ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon", spec)
        for name in ("archive", "run"):
            self.assertTrue(os.access(out_dir / "scripta" / name, os.X_OK))
        self.assertEqual(subprocess.run(
            [str(out_dir / "scripta/run"), "booted"], capture_output=True
        ).returncode, 2)

    def test_deterministic_generation_across_distinct_destinations(self) -> None:
        out_1 = self.tmp / "run-one"
        out_2 = self.tmp / "run two with spaces"
        common = [
            "--name",
            "Steady App",
            "--route-namespace",
            "@example/steady-app",
            "--bundle-id",
            "com.example.steady-app",
            "--apple-url",
            "https://github.com/faberlang/apple.git",
            "--apple-revision",
            "9bd5ff3a1b2c3d4e",
        ]
        res_1 = run_scaffold("--out", str(out_1), *common)
        res_2 = run_scaffold("--out", str(out_2), *common)
        self.assertEqual(res_1.returncode, 0, msg=res_1.stderr)
        self.assertEqual(res_2.returncode, 0, msg=res_2.stderr)

        snap_1 = snapshot_tree(out_1)
        snap_2 = snapshot_tree(out_2)
        self.assertEqual(snap_1, snap_2)

    def test_refuses_to_overwrite_existing_work(self) -> None:
        # 1. Non-empty directory.
        non_empty = self.tmp / "existing-dir"
        non_empty.mkdir()
        sentinel = non_empty / "keep.txt"
        sentinel.write_text("precious", encoding="utf-8")
        res = run_scaffold(
            "--out",
            str(non_empty),
            "--name",
            "Test App",
            "--route-namespace",
            "@example/test-app",
            "--bundle-id",
            "com.example.test-app",
            "--apple-path",
            "../../apple",
        )
        self.assertEqual(res.returncode, 2)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "precious")
        self.assertEqual(sorted(p.name for p in non_empty.iterdir()), ["keep.txt"])

        # 2. Directory containing only a hidden dotfile.
        hidden_dir = self.tmp / "hidden-dir"
        hidden_dir.mkdir()
        dotfile = hidden_dir / ".keep"
        dotfile.write_text("dot", encoding="utf-8")
        res_dot = run_scaffold(
            "--out",
            str(hidden_dir),
            "--name",
            "Test App",
            "--route-namespace",
            "@example/test-app",
            "--bundle-id",
            "com.example.test-app",
            "--apple-path",
            "../../apple",
        )
        self.assertEqual(res_dot.returncode, 2)
        self.assertEqual(dotfile.read_text(encoding="utf-8"), "dot")

        # 3. Existing regular file.
        existing_file = self.tmp / "existing-file"
        existing_file.write_text("do not touch", encoding="utf-8")
        res_file = run_scaffold(
            "--out",
            str(existing_file),
            "--name",
            "Test App",
            "--route-namespace",
            "@example/test-app",
            "--bundle-id",
            "com.example.test-app",
            "--apple-path",
            "../../apple",
        )
        self.assertEqual(res_file.returncode, 2)
        self.assertEqual(existing_file.read_text(encoding="utf-8"), "do not touch")

        # 4. Existing symlink.
        target = self.tmp / "symlink-target"
        target.mkdir()
        link = self.tmp / "existing-link"
        os.symlink(target, link)
        res_link = run_scaffold(
            "--out",
            str(link),
            "--name",
            "Test App",
            "--route-namespace",
            "@example/test-app",
            "--bundle-id",
            "com.example.test-app",
            "--apple-path",
            "../../apple",
        )
        self.assertEqual(res_link.returncode, 2)
        self.assertTrue(link.is_symlink())
        self.assertEqual(list(target.iterdir()), [])

        # 5. Empty existing directory succeeds; re-running into it refuses.
        empty_dir = self.tmp / "empty-dir"
        empty_dir.mkdir()
        first = run_scaffold(
            "--out",
            str(empty_dir),
            "--name",
            "Test App",
            "--route-namespace",
            "@example/test-app",
            "--bundle-id",
            "com.example.test-app",
            "--apple-path",
            "../../apple",
        )
        self.assertEqual(first.returncode, 0, msg=first.stderr)
        before = snapshot_tree(empty_dir)
        second = run_scaffold(
            "--out",
            str(empty_dir),
            "--name",
            "Other App",
            "--route-namespace",
            "@example/other-app",
            "--bundle-id",
            "com.example.other-app",
            "--apple-path",
            "../../apple",
        )
        self.assertEqual(second.returncode, 2)
        self.assertEqual(snapshot_tree(empty_dir), before)

    def test_invalid_inputs_fail_without_creating_output(self) -> None:
        bad_cases: List[Tuple[str, List[str]]] = [
            (
                "empty name",
                [
                    "--name", "",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "symbol-only name",
                [
                    "--name", "---",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "newline name",
                [
                    "--name", "Bad\nName",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "single-segment bundle id",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "myapp",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "underscore bundle id",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.my_app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "leading hyphen bundle id",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "-com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "route namespace missing at",
                [
                    "--name", "App",
                    "--route-namespace", "example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "route namespace uppercase",
                [
                    "--name", "App",
                    "--route-namespace", "@Example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "reserved route namespace",
                [
                    "--name", "App",
                    "--route-namespace", "@faberlang/apple",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "bad package name",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--package", "Bad_Pkg",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                ],
            ),
            (
                "missing apple dependency",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                ],
            ),
            (
                "absolute apple path",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "/abs/path/to/apple",
                ],
            ),
            (
                "tilde apple path",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "~/apple",
                ],
            ),
            (
                "file url apple dep",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "file:///abs/path/to/apple",
                    "--apple-branch", "main",
                ],
            ),
            (
                "http url apple dep",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "http://github.com/faberlang/apple.git",
                    "--apple-branch", "main",
                ],
            ),
            (
                "apple path combined with url",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "../../apple",
                    "--apple-url", "https://github.com/faberlang/apple.git",
                ],
            ),
            (
                "apple url missing ref",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "https://github.com/faberlang/apple.git",
                ],
            ),
            (
                "apple url multiple refs",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "https://github.com/faberlang/apple.git",
                    "--apple-branch", "main",
                    "--apple-revision", "9bd5ff3",
                ],
            ),
            (
                "invalid apple branch",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "https://github.com/faberlang/apple.git",
                    "--apple-branch", "-main",
                ],
            ),
            (
                "invalid apple revision",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "https://github.com/faberlang/apple.git",
                    "--apple-revision", "not-a-sha",
                ],
            ),
            (
                "invalid apple from semver",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "https://github.com/faberlang/apple.git",
                    "--apple-from", "v1.0",
                ],
            ),
            (
                "windows drive apple path",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-path", "C:\\repos\\apple",
                ],
            ),
            (
                "ssh url missing repo path",
                [
                    "--name", "App",
                    "--route-namespace", "@example/app",
                    "--bundle-id", "com.example.app",
                    "--apple-url", "https://github.com",
                    "--apple-branch", "main",
                ],
            ),
        ]
        for idx, (label, args) in enumerate(bad_cases):
            with self.subTest(case=label):
                out_dir = self.tmp / f"bad-{idx}"
                res = run_scaffold("--out", str(out_dir), *args)
                self.assertEqual(res.returncode, 2, msg=f"{label}: {res.stdout} {res.stderr}")
                self.assertFalse(out_dir.exists(), msg=f"{label}: should not create output dir")


if __name__ == "__main__":
    unittest.main()
