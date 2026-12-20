#!/usr/bin/env python3
"""Fixture tests for scripta/select-ios-simulator and scripta/run-hello-ios-simulator."""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
SELECTOR = REPO_ROOT / "scripta" / "select-ios-simulator"
RUNNER = REPO_ROOT / "scripta" / "run-hello-ios-simulator"


def make_device(
    udid: str,
    name: str,
    *,
    state: str = "Shutdown",
    is_available: bool | None = True,
    availability_error: str | None = None,
    device_type: str | None = None,
    is_deleted: bool = False,
) -> dict:
    entry: dict = {
        "udid": udid,
        "name": name,
        "state": state,
    }
    if is_available is not None:
        entry["isAvailable"] = is_available
    if availability_error is not None:
        entry["availabilityError"] = availability_error
    if device_type is not None:
        entry["deviceTypeIdentifier"] = device_type
    if is_deleted:
        entry["isDeleted"] = True
    return entry


def run_selector(payload: dict | str, *args: str) -> subprocess.CompletedProcess[str]:
    stdin_text = payload if isinstance(payload, str) else json.dumps(payload)
    return subprocess.run(
        [sys.executable, str(SELECTOR), "--input", "-", *args],
        input=stdin_text,
        capture_output=True,
        text=True,
        check=False,
    )


class SelectIOSSimulatorTests(unittest.TestCase):
    def test_ios_17_only_fails_even_when_booted(self) -> None:
        payload = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-17-5": [
                    make_device(
                        "11111111-1111-1111-1111-111111111111",
                        "iPhone 15 Pro",
                        state="Booted",
                        device_type="com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro",
                    )
                ]
            }
        }
        res = run_selector(payload)
        self.assertNotEqual(res.returncode, 0)
        self.assertEqual(res.stdout, "")
        self.assertIn("iOS >= 18.0", res.stderr)
        self.assertIn("iOS 17.5", res.stderr)

    def test_mixed_platform_runtimes_ignore_non_ios(self) -> None:
        ios_udid = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        payload = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.tvOS-99-0": [
                    make_device(
                        "22222222-2222-2222-2222-222222222222",
                        "Apple TV iPhone Fake",
                        state="Booted",
                        device_type="com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K",
                    )
                ],
                "com.apple.CoreSimulator.SimRuntime.watchOS-99-0": [
                    make_device(
                        "33333333-3333-3333-3333-333333333333",
                        "iPhone Watch",
                        state="Booted",
                        device_type="com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Ultra",
                    )
                ],
                "com.apple.CoreSimulator.SimRuntime.xrOS-99-0": [
                    make_device(
                        "44444444-4444-4444-4444-444444444444",
                        "Apple Vision Pro",
                        state="Booted",
                        device_type="com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro",
                    )
                ],
                "com.apple.CoreSimulator.SimRuntime.visionOS-99-0": [
                    make_device(
                        "55555555-5555-5555-5555-555555555555",
                        "iPhone Vision",
                        state="Booted",
                    )
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                    make_device(
                        ios_udid,
                        "iPhone 16",
                        state="Shutdown",
                        device_type="com.apple.CoreSimulator.SimDeviceType.iPhone-16",
                    )
                ],
            }
        }
        res = run_selector(payload, "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["udid"], ios_udid)
        self.assertEqual(data["ios_version"], "18.4")
        self.assertEqual(data["selection_reason"], "auto-highest-ios")

    def test_unavailable_devices_are_skipped(self) -> None:
        good_udid = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
        payload = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
                    make_device(
                        "11111111-1111-1111-1111-000000000001",
                        "iPhone 17 Pro",
                        state="Booted",
                        is_available=False,
                    ),
                    make_device(
                        "11111111-1111-1111-1111-000000000002",
                        "iPhone 17",
                        is_available=True,
                        availability_error="runtime profile not found",
                    ),
                    make_device(
                        "11111111-1111-1111-1111-000000000003",
                        "iPhone 17e",
                        is_available=None,
                    ),
                    make_device(
                        "11111111-1111-1111-1111-000000000004",
                        "iPhone Air",
                        is_available=True,
                        is_deleted=True,
                    ),
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-18-1": [
                    make_device(
                        good_udid,
                        "iPhone 16",
                        state="Shutdown",
                        is_available=True,
                        device_type="com.apple.CoreSimulator.SimDeviceType.iPhone-16",
                    )
                ],
            }
        }
        res = run_selector(payload)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout.strip(), good_udid)

    def test_duplicate_names_select_deterministically_by_udid(self) -> None:
        udid_low = "00000000-0000-0000-0000-00000000000A"
        udid_high = "00000000-0000-0000-0000-00000000000F"

        payload_a = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
                    make_device(udid_high, "iPhone 16", state="Shutdown"),
                    make_device(udid_low, "iPhone 16", state="Shutdown"),
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [
                    make_device(
                        "00000000-0000-0000-0000-000000000001",
                        "iPhone 16",
                        state="Booted",
                    )
                ],
            }
        }
        payload_b = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [
                    make_device(
                        "00000000-0000-0000-0000-000000000001",
                        "iPhone 16",
                        state="Booted",
                    )
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
                    make_device(udid_low, "iPhone 16", state="Shutdown"),
                    make_device(udid_high, "iPhone 16", state="Shutdown"),
                ],
            }
        }

        res_a = run_selector(payload_a)
        res_b = run_selector(payload_b)
        self.assertEqual(res_a.returncode, 0, res_a.stderr)
        self.assertEqual(res_b.returncode, 0, res_b.stderr)
        self.assertEqual(res_a.stdout.strip(), udid_low)
        self.assertEqual(res_b.stdout.strip(), udid_low)

    def test_numeric_version_ordering_beats_lexicographic_and_older_booted(self) -> None:
        udid_18_2_booted = "11111111-1111-1111-1111-111111111802"
        udid_18_10_shut = "11111111-1111-1111-1111-111111111810"
        udid_18_10_1 = "11111111-1111-1111-1111-111111181001"
        udid_26_0 = "11111111-1111-1111-1111-111111112600"

        payload_18 = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
                    make_device(udid_18_2_booted, "iPhone 16", state="Booted")
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-18-10": [
                    make_device(udid_18_10_shut, "iPhone 16", state="Shutdown")
                ],
            }
        }
        res = run_selector(payload_18, "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(res.stdout)["udid"], udid_18_10_shut)

        payload_patch = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-10": [
                    make_device(udid_18_10_shut, "iPhone 16", state="Booted")
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-18-10-1": [
                    make_device(udid_18_10_1, "iPhone 16", state="Shutdown")
                ],
            }
        }
        res = run_selector(payload_patch, "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["udid"], udid_18_10_1)
        self.assertEqual(data["ios_version"], "18.10.1")

        payload_26 = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-10": [
                    make_device(udid_18_10_shut, "iPhone 16", state="Booted")
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
                    make_device(udid_26_0, "iPhone 17", state="Shutdown")
                ],
            }
        }
        res = run_selector(payload_26, "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(res.stdout)["udid"], udid_26_0)

    def test_prefers_booted_within_highest_eligible_runtime(self) -> None:
        shut_udid = "00000000-0000-0000-0000-000000000001"
        booted_udid = "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"
        payload = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
                    make_device(shut_udid, "iPhone 17", state="Shutdown"),
                    make_device(booted_udid, "iPhone 17 Pro", state="Booted"),
                ]
            }
        }
        res = run_selector(payload, "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["udid"], booted_udid)
        self.assertEqual(data["selection_reason"], "auto-highest-ios-booted")

    def test_invalid_explicit_udid_overrides_never_fallback(self) -> None:
        good_udid = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        ios17_udid = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
        tvos_udid = "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC"
        unavail_udid = "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD"
        ipad_udid = "EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE"

        payload = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
                    make_device(good_udid, "iPhone 16", state="Booted"),
                    make_device(
                        unavail_udid,
                        "iPhone 16 Pro",
                        is_available=False,
                        availability_error="missing runtime",
                    ),
                    make_device(
                        ipad_udid,
                        "iPad Air",
                        device_type="com.apple.CoreSimulator.SimDeviceType.iPad-Air",
                    ),
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-17-5": [
                    make_device(ios17_udid, "iPhone 15")
                ],
                "com.apple.CoreSimulator.SimRuntime.tvOS-18-5": [
                    make_device(tvos_udid, "Apple TV")
                ],
            }
        }

        cases = [
            ("", "invalid explicit simulator UDID"),
            ("not-a-uuid", "invalid explicit simulator UDID"),
            ("99999999-9999-9999-9999-999999999999", "not found"),
            (ios17_udid, "iOS 17.5"),
            (tvos_udid, "non-iOS runtime"),
            (unavail_udid, "missing runtime"),
        ]
        for bad_udid, expected_msg in cases:
            with self.subTest(bad_udid=bad_udid):
                res = run_selector(payload, "--udid", bad_udid)
                self.assertNotEqual(res.returncode, 0)
                self.assertEqual(res.stdout, "")
                self.assertIn(expected_msg, res.stderr)

        # Explicit iPad is rejected when --device-family iphone is explicitly set...
        res = run_selector(payload, "--udid", ipad_udid, "--device-family", "iphone")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("device family 'iphone'", res.stderr)

        # ...and accepted when --device-family is omitted (case-insensitive UDID).
        res = run_selector(payload, "--udid", ipad_udid.lower(), "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["udid"], ipad_udid)
        self.assertEqual(data["selection_reason"], "explicit-udid")

    def test_no_match_cases(self) -> None:
        res_empty = run_selector({"devices": {}})
        self.assertNotEqual(res_empty.returncode, 0)
        self.assertIn("no available iphone simulator", res_empty.stderr)
        self.assertIn("no simulator devices reported", res_empty.stderr)

        ipad_only = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
                    make_device(
                        "EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE",
                        "iPad Pro",
                        device_type="com.apple.CoreSimulator.SimDeviceType.iPad-Pro",
                    )
                ]
            }
        }
        res_ipad = run_selector(ipad_only)
        self.assertNotEqual(res_ipad.returncode, 0)
        self.assertIn("no available iphone simulator", res_ipad.stderr)

        res_ipad_ok = run_selector(ipad_only, "--device-family", "ipad")
        self.assertEqual(res_ipad_ok.returncode, 0, res_ipad_ok.stderr)

    def test_malformed_json_duplicate_udid_and_bad_flags(self) -> None:
        res_bad_json = run_selector("{not json")
        self.assertNotEqual(res_bad_json.returncode, 0)
        self.assertIn("invalid JSON", res_bad_json.stderr)

        res_no_devices = run_selector({"runtimes": []})
        self.assertNotEqual(res_no_devices.returncode, 0)
        self.assertIn("'devices'", res_no_devices.stderr)

        dup_udid = "12121212-1212-1212-1212-121212121212"
        res_dup = run_selector(
            {
                "devices": {
                    "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [make_device(dup_udid, "A")],
                    "com.apple.CoreSimulator.SimRuntime.iOS-18-1": [make_device(dup_udid, "B")],
                }
            }
        )
        self.assertNotEqual(res_dup.returncode, 0)
        self.assertIn("duplicate simulator UDID", res_dup.stderr)

        res_bad_min = run_selector({"devices": {}}, "--min-ios", "iOS18")
        self.assertEqual(res_bad_min.returncode, 2)
        self.assertIn("invalid --min-ios", res_bad_min.stderr)

        res_bad_timeout = run_selector({"devices": {}}, "--simctl-timeout", "0")
        self.assertEqual(res_bad_timeout.returncode, 2)
        self.assertIn("invalid timeout", res_bad_timeout.stderr)

    def test_simctl_timeout_is_bounded(self) -> None:
        tmp = Path(tempfile.mkdtemp(prefix="select-sim-timeout-"))
        try:
            fake_xcrun = tmp / "xcrun"
            fake_xcrun.write_text("#!/bin/sh\nsleep 5\n", encoding="utf-8")
            fake_xcrun.chmod(fake_xcrun.stat().st_mode | stat.S_IXUSR)

            env = os.environ.copy()
            env["PATH"] = f"{tmp}:{env.get('PATH', '')}"
            res = subprocess.run(
                [sys.executable, str(SELECTOR), "--simctl-timeout", "0.2"],
                capture_output=True,
                text=True,
                env=env,
                timeout=5,
                check=False,
            )
            self.assertEqual(res.returncode, 1)
            self.assertIn("timed out", res.stderr)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


class RunHelloIOSSimulatorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="run-hello-ios-test-"))
        self.addCleanup(lambda: shutil.rmtree(self.tmp, ignore_errors=True))
        self.bin_dir = self.tmp / "bin"
        self.bin_dir.mkdir()
        self.log_file = self.tmp / "calls.log"
        self.state_file = self.tmp / "state.json"
        self.derived_data = self.tmp / "dd"

        # Copy repo scripts into a temp workspace root so we can substitute build-hello-ios
        # without ever touching real simulators or the repo tree.
        self.fake_root = self.tmp / "repo"
        (self.fake_root / "scripta").mkdir(parents=True)
        for name in ("select-ios-simulator", "run-hello-ios-simulator"):
            dest = self.fake_root / "scripta" / name
            shutil.copy2(REPO_ROOT / "scripta" / name, dest)
            dest.chmod(dest.stat().st_mode | stat.S_IXUSR)

        self.build_script = self.fake_root / "scripta" / "build-hello-ios"
        self.runner = self.fake_root / "scripta" / "run-hello-ios-simulator"

        self.target_udid = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        self._write_fake_xcrun()
        self._write_fake_build_script()
        self._write_state(
            sim_state="Shutdown",
            installed={},
            data_containers={},
            fail_launch=False,
            bootstatus_sleep=0.0,
            change_container_on_launch=False,
        )

    def _write_state(self, **kwargs: object) -> None:
        self.state_file.write_text(json.dumps(kwargs), encoding="utf-8")

    def _write_fake_xcrun(self) -> None:
        fake_xcrun = self.bin_dir / "xcrun"
        fake_xcrun.write_text(
            f"""#!/usr/bin/env python3
import json, os, sys, time
from pathlib import Path

log_file = Path({str(self.log_file)!r})
state_file = Path({str(self.state_file)!r})
udid = {self.target_udid!r}
state = json.loads(state_file.read_text(encoding="utf-8"))

args = sys.argv[1:]
with log_file.open("a", encoding="utf-8") as fh:
    fh.write("xcrun " + " ".join(args) + "\\n")

if args[:4] == ["simctl", "list", "devices", "available"]:
    payload = {{
        "devices": {{
            "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
                {{
                    "udid": udid,
                    "name": "iPhone 16 Test",
                    "state": state["sim_state"],
                    "isAvailable": True,
                    "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
                }}
            ]
        }}
    }}
    print(json.dumps(payload))
    sys.exit(0)

if args[:2] == ["simctl", "boot"]:
    assert args[2] == udid
    state["sim_state"] = "Booted"
    state_file.write_text(json.dumps(state), encoding="utf-8")
    sys.exit(0)

if args[:2] == ["simctl", "bootstatus"]:
    if state.get("bootstatus_sleep", 0) > 0:
        time.sleep(state["bootstatus_sleep"])
    sys.exit(0)

if args[:2] == ["simctl", "install"]:
    dev, app_path = args[2], args[3]
    assert dev == udid
    import plistlib
    with (Path(app_path) / "Info.plist").open("rb") as fh:
        bid = plistlib.load(fh)["CFBundleIdentifier"]
    state["installed"][bid] = f"/fake/containers/bundle/{{bid}}/HelloIOS.app"
    state["data_containers"].setdefault(bid, f"/fake/containers/data/{{bid}}")
    state_file.write_text(json.dumps(state), encoding="utf-8")
    sys.exit(0)

if args[:2] == ["simctl", "terminate"]:
    sys.stderr.write("An error was encountered processing the command (domain=NSPOSIXErrorDomain, code=3):\\nfound nothing to terminate\\n")
    sys.exit(3)

if args[:2] == ["simctl", "launch"]:
    if state.get("fail_launch"):
        sys.stderr.write("Failed to launch process: simulated launch error\\n")
        sys.exit(42)
    bid = args[3]
    if state.get("change_container_on_launch"):
        state["data_containers"][bid] = f"/fake/containers/data/{{bid}}-CHANGED"
        state_file.write_text(json.dumps(state), encoding="utf-8")
    print(f"{{bid}}: 12345")
    sys.exit(0)

if args[:2] == ["simctl", "get_app_container"]:
    bid, kind = args[3], args[4]
    if bid not in state["installed"]:
        sys.stderr.write("No such file or directory\\n")
        sys.exit(2)
    if kind == "app":
        print(state["installed"][bid])
    else:
        print(state["data_containers"][bid])
    sys.exit(0)

sys.stderr.write(f"unexpected xcrun call: {{args}}\\n")
sys.exit(99)
""",
            encoding="utf-8",
        )
        fake_xcrun.chmod(fake_xcrun.stat().st_mode | stat.S_IXUSR)

    def _write_fake_build_script(self, *, fail: bool = False) -> None:
        self.build_script.write_text(
            f"""#!/usr/bin/env python3
import plistlib, sys
from pathlib import Path

log_file = Path({str(self.log_file)!r})
args = sys.argv[1:]
with log_file.open("a", encoding="utf-8") as fh:
    fh.write("build " + " ".join(args) + "\\n")

if {fail!r}:
    sys.stderr.write("ERROR: simulated xcodebuild failure\\n")
    sys.exit(65)

dd = Path(args[args.index("--derived-data") + 1])
cfg = args[args.index("--configuration") + 1]
bundle_id = args[args.index("--bundle-id") + 1]
app = dd / "Build" / "Products" / f"{{cfg}}-iphonesimulator" / "HelloIOS.app"
app.mkdir(parents=True, exist_ok=True)
with (app / "Info.plist").open("wb") as fh:
    plistlib.dump({{"CFBundleIdentifier": bundle_id}}, fh)
""",
            encoding="utf-8",
        )
        self.build_script.chmod(self.build_script.stat().st_mode | stat.S_IXUSR)

    def _run(self, *args: str) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        env["PATH"] = f"{self.bin_dir}:{env.get('PATH', '')}"
        return subprocess.run(
            [sys.executable, str(self.runner), "--derived-data", str(self.derived_data), *args],
            capture_output=True,
            text=True,
            env=env,
            timeout=10,
            check=False,
        )

    def test_cold_build_install_launch_and_relaunch_retain_container(self) -> None:
        res = self._run("--isolated", "--format", "json")
        self.assertEqual(res.returncode, 0, res.stderr)
        report = json.loads(res.stdout)
        self.assertEqual(report["udid"], self.target_udid)
        self.assertEqual(report["state_before"], "Shutdown")
        self.assertEqual(report["bundle_id"], "org.faberlang.hello-ios.verify")
        self.assertEqual(report["pid"], 12345)
        self.assertIn("HelloIOS.app", report["app_path"])
        data_container = report["data_container"]

        log_lines = self.log_file.read_text(encoding="utf-8").splitlines()
        self.assertTrue(any(f"simctl boot {self.target_udid}" in line for line in log_lines))
        self.assertTrue(any(f"simctl bootstatus {self.target_udid} -b" in line for line in log_lines))
        self.assertTrue(
            any(
                f"--destination platform=iOS Simulator,id={self.target_udid}" in line
                and "--bundle-id org.faberlang.hello-ios.verify" in line
                for line in log_lines
            )
        )
        self.assertFalse(any("erase" in line or "uninstall" in line or "shutdown" in line for line in log_lines))

        # Now relaunch and verify build/install are skipped and container is retained.
        self.log_file.write_text("", encoding="utf-8")
        res_relaunch = self._run("--isolated", "--relaunch", "--format", "json")
        self.assertEqual(res_relaunch.returncode, 0, res_relaunch.stderr)
        relaunch_report = json.loads(res_relaunch.stdout)
        self.assertEqual(relaunch_report["mode"], "relaunch")
        self.assertEqual(relaunch_report["data_container"], data_container)
        self.assertTrue(relaunch_report["container_retained"])
        relaunch_log = self.log_file.read_text(encoding="utf-8")
        self.assertNotIn("build ", relaunch_log)
        self.assertNotIn("simctl install", relaunch_log)
        self.assertIn("simctl launch", relaunch_log)

    def test_propagates_build_and_launch_errors_and_bounds_boot_wait(self) -> None:
        self._write_fake_build_script(fail=True)
        res_build = self._run("--format", "json")
        self.assertEqual(res_build.returncode, 1)
        self.assertIn("simulated xcodebuild failure", res_build.stderr)

        self._write_fake_build_script(fail=False)
        self._write_state(
            sim_state="Booted",
            installed={},
            data_containers={},
            fail_launch=True,
            bootstatus_sleep=0.0,
            change_container_on_launch=False,
        )
        res_launch = self._run()
        self.assertEqual(res_launch.returncode, 1)
        self.assertIn("simulated launch error", res_launch.stderr)

        # Boot timeout bound
        self._write_state(
            sim_state="Shutdown",
            installed={},
            data_containers={},
            fail_launch=False,
            bootstatus_sleep=5.0,
            change_container_on_launch=False,
        )
        res_timeout = self._run("--boot-timeout", "0.2")
        self.assertEqual(res_timeout.returncode, 1)
        self.assertIn("timed out", res_timeout.stderr)

    def test_relaunch_fails_if_not_installed_or_container_changes(self) -> None:
        res_missing = self._run("--relaunch", "--bundle-id", "org.faberlang.hello-ios.missing")
        self.assertEqual(res_missing.returncode, 1)
        self.assertIn("app is not installed", res_missing.stderr)

        self._write_state(
            sim_state="Booted",
            installed={"org.faberlang.hello-ios.verify": "/fake/app"},
            data_containers={"org.faberlang.hello-ios.verify": "/fake/data"},
            fail_launch=False,
            bootstatus_sleep=0.0,
            change_container_on_launch=True,
        )
        res_changed = self._run("--relaunch", "--isolated")
        self.assertEqual(res_changed.returncode, 1)
        self.assertIn("data container changed across relaunch", res_changed.stderr)

    def test_isolated_and_bundle_id_are_mutually_exclusive(self) -> None:
        res = self._run("--isolated", "--bundle-id", "org.faberlang.hello-ios.custom")
        self.assertEqual(res.returncode, 2)
        self.assertIn("mutually exclusive", res.stderr)


if __name__ == "__main__":
    unittest.main()
