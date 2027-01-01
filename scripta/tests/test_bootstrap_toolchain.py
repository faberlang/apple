import importlib.util
import importlib.machinery
import json
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "bootstrap-toolchain"
SPEC = importlib.util.spec_from_loader(
    "bootstrap_toolchain", importlib.machinery.SourceFileLoader("bootstrap_toolchain", str(SCRIPT))
)
bootstrap = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(bootstrap)


class BootstrapDiscoveryTests(unittest.TestCase):
    def _run_discovery(self, hir=173, target_line=None):
        if target_line is None:
            target_line = (
                "swift available=yes check=no build=yes run=yes package=yes leaves=- "
                "note=bundled input_tiers=hir plugin=in-process://faber-emit-swift"
            )
        results = [
            subprocess.CompletedProcess([], 0, "faber 1.45.0\n", ""),
            subprocess.CompletedProcess(
                [],
                0,
                json.dumps(
                    {
                        "schema_versions": {"hir": hir},
                        "in_process_emitters": ["swift"],
                    }
                ),
                "",
            ),
            subprocess.CompletedProcess([], 0, target_line + "\n", ""),
        ]
        with patch.object(bootstrap.subprocess, "run", side_effect=results):
            return bootstrap.verify_toolchain(
                {"FABER": "/pinned/faber"}, {"version": "1.45.0"}, 173
            )

    def test_rejects_wrong_json_hir_schema(self):
        with self.assertRaisesRegex(bootstrap.BootstrapError, "HIR schema mismatch"):
            self._run_discovery(hir=172)

    def test_rejects_missing_swift_target(self):
        with self.assertRaisesRegex(bootstrap.BootstrapError, "did not list target 'swift'"):
            self._run_discovery(target_line="metal available=yes package=yes plugin=in-process://faber-emit-metal")

    def test_accepts_pinned_bundled_swift_target(self):
        report = self._run_discovery()
        self.assertEqual(report["hirSchema"], 173)
        self.assertEqual(report["resolvedPlugin"], "in-process://faber-emit-swift")
        self.assertTrue(report["supportsPackage"])


if __name__ == "__main__":
    unittest.main()
