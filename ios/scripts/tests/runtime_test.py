"""Fixture-only tests. Never invoke Xcode or the simulator service."""

import contextlib
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import runtime

KEY = "com.apple.CoreSimulator.SimRuntime.iOS-27-1"
MODEL = {"name": "iPhone Duo", "identifier": "duo"}
RUNTIME = dict(identifier=KEY, isAvailable=True, version="27.1", supportedDeviceTypes=[MODEL])


class MatrixTests(unittest.TestCase):
    def test_plans_run_once_per_resolved_destination(self):
        # Copy the gate into an isolated script tree. All helpers are fakes.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gate = root / "check-ios.sh"
            gate.write_text((runtime.IOS / "scripts/check-ios.sh").read_text())
            (root / "common.sh").write_text("""
set -eu
require_xcode() { :; }
target_sim_udid() { echo "${1#alias-}"; }
sim_hold() { echo "hold $1"; }
sim_release() { echo release; }
""")
            (root / "tests").mkdir()
            for helper in re.findall(r'"\$here/([\w./-]+)"', gate.read_text()):
                stub = root / helper
                if helper.endswith(".py"):
                    stub.touch()
                else:
                    stub.write_text(
                        "#!/bin/bash\n" + ('echo "$@"\n' if helper == "test.sh" else "exit 0\n")
                    )
                    stub.chmod(0o755)
            for second, count in [("alias-first", 1), ("second", 2)]:
                lines = subprocess.check_output(
                    ["bash", str(gate), "first", second], text=True
                ).splitlines()
                expected = []
                for name in ["first", "second"][:count]:
                    expected.extend(
                        [f"hold {name}", f"Unit {name}", f"UI {name}", f"Intents {name}", "release"]
                    )
                self.assertEqual(lines[:-1], expected)


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.calls = self.enter_patch(patch.object(runtime.subprocess, "run"))
        self.output = self.enter_patch(patch.object(runtime, "output", return_value="new-id"))
        self.inventory = self.enter_patch(patch.object(runtime, "inventory"))
        self.enter_patch(patch.dict(os.environ, {"IOS_RUNTIME_PINS": "parity"}))

    def enter_patch(self, mock):
        self.addCleanup(mock.stop)
        return mock.start()

    def test_roles_follow_sdk_and_collapse(self):
        self.output.side_effect = ["27.0", "/Applications/Xcode.app", "27.2", "/Applications/Xcode.app"]
        self.assertEqual(runtime.base_name(runtime.current("27.0")), runtime.base_name("27.0"))
        self.assertEqual(runtime.base_name(runtime.current("27.0")), "quickR iOS27-2")

    def test_existing_worktree_device_is_reused(self):
        device = dict(
            name="quickR iOS27-1 iPhone Duo worktree",
            udid="id",
            isAvailable=True,
            deviceTypeIdentifier="duo",
        )
        self.inventory.side_effect = [{"runtimes": [RUNTIME]}, {"devices": {KEY: [device]}}]
        self.assertEqual(runtime.ensure("27.1", "iPhone Duo", " worktree"), "id")
        self.output.assert_not_called()
        self.calls.assert_not_called()

    def test_download_and_create(self):
        self.inventory.side_effect = [{"runtimes": []}, {"runtimes": [RUNTIME]}, {"devices": {}}]
        self.assertEqual(runtime.ensure("27.1", "iPhone Duo", " worktree"), "new-id")
        self.calls.assert_called_once_with(
            ["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", "27.1"],
            stdout=sys.stderr,
            check=True,
        )
        self.output.assert_called_once_with(
            "xcrun", "simctl", "create", "quickR iOS27-1 iPhone Duo worktree", "duo", KEY
        )

    def test_no_silent_fallback(self):
        self.inventory.return_value = {"runtimes": [RUNTIME]}
        with self.assertRaises(ValueError):
            runtime.ensure("27.0", "iPhone 17")
        with self.assertRaises(ValueError):
            runtime.ensure("27.1", "iPhone 17")
        self.output.assert_not_called()

    def test_clean_machine_skips_duo_only_download(self):
        self.inventory.return_value = {"runtimes": []}
        self.assertEqual(runtime.compatible("27.0", "27.1", "iPhone 16 Pro Max", True), "27.0")
        self.calls.assert_not_called()

    def test_device_specific_sdk(self):
        self.inventory.return_value = {"runtimes": [RUNTIME]}
        self.assertEqual(runtime.compatible("27.0", "27.1", "iPhone 16 Pro Max", True), "27.0")
        self.assertEqual(runtime.compatible("27.0", "27.1", "iPhone Duo", True), "27.1")
        self.calls.assert_not_called()

    def test_ci_uses_exact_model_on_exact_floor(self):
        def device(name):
            return dict(name=name, udid=name, isAvailable=True, deviceTypeIdentifier="duo")

        self.inventory.side_effect = [
            {"runtimes": [RUNTIME]},
            {
                "devices": {
                    KEY: [device("iPhone 16"), device("iPhone Duo")],
                    "other": [device("iPhone Duo")],
                }
            },
        ]
        self.assertEqual(runtime.ensure("27.1", "iPhone Duo"), "iPhone Duo")
        self.calls.assert_not_called()
        self.output.assert_not_called()

    def test_ci_runtime_override_is_exact_and_never_downloads(self):
        duo_only = dict(RUNTIME, identifier=KEY + "-duo", version="27.2")
        general = dict(
            identifier="com.apple.CoreSimulator.SimRuntime.iOS-27-2",
            isAvailable=True,
            version="27.2",
            supportedDeviceTypes=[{"name": "iPhone 16 Pro Max", "identifier": "max"}],
        )
        spec = '    iOS: "27.0"\n'
        with (
            patch.object(runtime.Path, "read_text", return_value=spec),
            patch.object(runtime, "current", return_value="27.1"),
            contextlib.redirect_stdout(io.StringIO()) as out,
            contextlib.redirect_stderr(io.StringIO()) as err,
        ):
            # The runtime that simulates the model is the one used, and a device is made on it.
            with patch.dict(os.environ, {"IOS_CI_RUNTIME": "27.2"}):
                self.inventory.side_effect = [{"runtimes": [duo_only, general]}, {"devices": {}}]
                runtime.main("ci", "")
                self.assertEqual(out.getvalue().strip(), "new-id")
                self.assertIn("testing on iOS 27.2, not the floor 27.0", err.getvalue())
                self.output.assert_called_once_with(
                    "xcrun", "simctl", "create", "quickR iOS27-2 iPhone 16 Pro Max", "max", "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
                )
                # Not on the machine: said so, nothing downloaded, no other runtime tried.
                self.output.reset_mock()
                self.inventory.side_effect = [{"runtimes": [duo_only, RUNTIME]}]
                with self.assertRaisesRegex(ValueError, "IOS_CI_RUNTIME: no installed iOS 27.2 runtime"):
                    runtime.main("ci", "")
            with patch.dict(os.environ, {"IOS_CI_RUNTIME": "26.4"}):
                with self.assertRaisesRegex(ValueError, "below the deployment floor"):
                    runtime.main("ci", "")
            self.calls.assert_not_called()
            self.output.assert_not_called()

    def test_audit(self):
        images = {}
        for build, key in [
            ("older", KEY),
            ("newer", KEY),
            ("parity", "old"),
            ("unclaimed", "free"),
            ("busy", "live"),
            ("custom", "override"),
        ]:
            images[build] = dict(
                platformIdentifier="com.apple.platform.iphonesimulator",
                runtimeIdentifier=key,
                version="26.2",
                state="Ready",
                build=build,
            )
        devices = {
            "live": [dict(name="a", udid="1", state="Booted")],
            "override": [dict(name="b", udid="2", state="Shutdown")],
        }
        self.inventory.side_effect = [
            images,
            {"devices": devices},
            {"iphoneos27.1": {"chosenRuntimeBuild": "older"}},
        ]
        with contextlib.redirect_stdout(io.StringIO()) as result:
            runtime.audit("27.0", "27.1", ["2"])
        report = result.getvalue()
        self.assertEqual(report.count("WARNING spare"), 1)
        for reason in (
            "ambiguous",
            "pinned",
            "chosenRuntimeBuild",
            "last used unknown",
            "active or unknown",
            "override",
        ):
            self.assertIn(reason, report)
        self.calls.assert_not_called()
        self.output.assert_not_called()

    def test_missing_sdk_metadata(self):
        self.inventory.side_effect = [{}, {"devices": {}}, {}]
        with self.assertRaises(ValueError):
            runtime.audit("27.0", "27.1", [])

    def test_ratchet(self):
        self.assertGreater(runtime.version("27.10"), runtime.version("27.9"))
        with patch.object(
            Path,
            "read_text",
            side_effect=[
                '    iOS: "27.1"\n    IPHONEOS_DEPLOYMENT_TARGET: "27.1"',
                '.iOS("27.1")',
                '    iOS: "27.2"',
            ],
        ):
            with self.assertRaisesRegex(ValueError, "backwards"):
                runtime.main("check", "base.yml")


if __name__ == "__main__":
    unittest.main()
