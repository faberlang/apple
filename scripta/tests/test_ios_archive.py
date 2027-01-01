#!/usr/bin/env python3
"""Local archive script tests with stubbed build and Xcode commands."""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class IOSArchiveTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-ios-archive-"))
        self.app = self.tmp / "generated app"
        (self.app / "host").mkdir(parents=True)
        scripts = self.app / "scripta"
        scripts.mkdir()
        self.script = scripts / "archive"
        # Use the template body from the repository, replacing scaffold tokens.
        template = (Path(__file__).resolve().parents[1] / "templates/ios-app/scripta/archive.tmpl").read_text()
        template = template.replace("{{SWIFT_NAME_SHELL}}", "DemoApp").replace("{{BUNDLE_ID_SHELL}}", "com.example.demo")
        self.script.write_text(template, encoding="utf-8")
        self.script.chmod(0o755)
        (self.app / "host" / "project.yml").write_text("name: DemoApp\n", encoding="utf-8")
        build = scripts / "build"
        build.write_text("#!/bin/sh\nprintf '%s\\n' \"$*\" > \"$PREPARE_LOG\"\n", encoding="utf-8")
        build.chmod(0o755)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self._stub("xcodegen", "#!/bin/sh\nexit 0\n")
        self._stub("xcodebuild", '''#!/usr/bin/env bash
set -eu
printf '%s\\n' "$*" > "$XCODE_LOG"
[[ "${XCODE_MODE:-ok}" != fail ]]
[[ "${XCODE_MODE:-ok}" != missing ]] || exit 0
archive=""
for ((i=1; i<=$#; i++)); do
  arg="${!i}"
  if [[ "$arg" == -archivePath ]]; then j=$((i+1)); archive="${!j}"; fi
done
mkdir -p "$archive/Products/Applications/DemoApp.app"
if [[ "${XCODE_MODE:-ok}" == malformed ]]; then printf nope > "$archive/Products/Applications/DemoApp.app/Info.plist"; exit 0; fi
python3 - "$archive/Products/Applications/DemoApp.app/Info.plist" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], 'wb') as f:
    info = {'CFBundleIdentifier':'com.example.demo', 'CFBundleShortVersionString':os.getenv('TEST_VERSION','1.0'), 'CFBundleVersion':os.getenv('TEST_BUILD','1')}
    if not os.getenv("NO_ICON"):
        info['CFBundleIcons'] = {'CFBundlePrimaryIcon': {'CFBundleIconName': 'AppIcon'}}
    plistlib.dump(info, f)
PY
''')
        self._stub("codesign", '''#!/bin/sh
if [ "${1:-}" = -dv ]; then echo "TeamIdentifier=${SIGNED_TEAM:-ABCDE12345}" >&2; exit 0; fi
exit "${CODESIGN_EXIT:-0}"
''')
        self._stub("sips", '''#!/bin/sh
echo "format: png"
echo "pixelWidth: ${ICON_SIZE:-1024}"
echo "pixelHeight: 1024"
echo "hasAlpha: ${ICON_ALPHA:-no}"
''')
        self.env = os.environ.copy()
        self.env.update({"PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}", "PREPARE_LOG": str(self.tmp / "prepare.log"), "XCODE_LOG": str(self.tmp / "xcode.log")})

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _stub(self, name: str, body: str) -> None:
        path = self.bin / name
        path.write_text(body, encoding="utf-8")
        path.chmod(0o755)

    def run_archive(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([str(self.script), *args], env={**self.env, **env}, capture_output=True, text=True)

    def test_unsigned_archive_and_version_overrides(self) -> None:
        output = self.tmp / "out.xcarchive"
        result = self.run_archive("--output", str(output), "--version", "2.4.1", "--build", "17", TEST_VERSION="2.4.1", TEST_BUILD="17")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--prepare-only --target device --configuration Release", (self.tmp / "prepare.log").read_text())
        args = (self.tmp / "xcode.log").read_text()
        self.assertIn("generic/platform=iOS", args)
        self.assertIn("MARKETING_VERSION=2.4.1", args)
        self.assertIn("CURRENT_PROJECT_VERSION=17", args)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", args)

    def test_refuses_existing_output_and_bad_or_missing_output(self) -> None:
        existing = self.tmp / "present.xcarchive"
        existing.mkdir()
        result = self.run_archive("--output", str(existing))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.tmp / "prepare.log").exists())
        result = self.run_archive()
        self.assertEqual(result.returncode, 2)
        result = self.run_archive("--output", str(self.tmp / "missing.xcarchive"), XCODE_MODE="missing")
        self.assertNotEqual(result.returncode, 0)
        result = self.run_archive("--output", str(self.tmp / "malformed.xcarchive"), XCODE_MODE="malformed")
        self.assertNotEqual(result.returncode, 0)

    def test_signed_archive_requires_icon_and_verifies_signature(self) -> None:
        output = self.tmp / "signed.xcarchive"
        no_icon = self.run_archive("--output", str(output), "--team", "ABCDE12345")
        self.assertNotEqual(no_icon.returncode, 0)
        self.assertNotIn("ABCDE12345", no_icon.stdout + no_icon.stderr)
        self.assertFalse((self.tmp / "prepare.log").exists())
        icon = self.app / "host/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        icon.parent.mkdir(parents=True)
        icon.write_bytes(b"png")
        unassigned = self.run_archive("--output", str(output), "--team", "ABCDE12345")
        self.assertIn("universal slot", unassigned.stderr)
        self._stub("plutil", "#!/bin/sh\necho AppIcon.png\n")
        for env in ({"ICON_ALPHA": "yes"}, {"ICON_SIZE": "512"}):
            invalid = self.run_archive("--output", str(output), "--team", "ABCDE12345", **env)
            self.assertNotEqual(invalid.returncode, 0)
            self.assertFalse((self.tmp / "prepare.log").exists())
        missing = self.run_archive("--output", str(self.tmp / "unassigned.xcarchive"), "--team", "ABCDE12345", NO_ICON="1")
        self.assertNotEqual(missing.returncode, 0)
        signed = self.run_archive("--output", str(output), "--team", "ABCDE12345")
        self.assertEqual(signed.returncode, 0, signed.stderr)
        args = (self.tmp / "xcode.log").read_text()
        self.assertIn("DEVELOPMENT_TEAM=ABCDE12345", args)
        self.assertIn("CODE_SIGN_STYLE=Automatic", args)
        self.assertNotIn("CODE_SIGN_IDENTITY=", args)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", args)
        self.assertNotIn("-allowProvisioningUpdates", args)
        self.assertNotIn("ABCDE12345", signed.stdout + signed.stderr)
        failed = self.run_archive("--output", str(self.tmp / "bad-signature.xcarchive"), "--team", "ABCDE12345", CODESIGN_EXIT="1")
        self.assertNotEqual(failed.returncode, 0)
        wrong_team = self.run_archive("--output", str(self.tmp / "wrong-team.xcarchive"), "--team", "ABCDE12345", SIGNED_TEAM="ZYXWV98765")
        self.assertNotEqual(wrong_team.returncode, 0)


if __name__ == "__main__":
    unittest.main()
