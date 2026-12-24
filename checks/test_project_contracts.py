"""Run the real checker against copied inputs, including plausible mistakes."""
from pathlib import Path
from shutil import copy2, copytree
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from project_contracts import ROOT


class ProjectContractsTest(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for name in ("Sources", "checks"):
            copytree(ROOT / name, self.root / name)
        for name in ("Info.plist", "Package.swift", "com.yost.macoptimizer.chargehelper.plist"):
            copy2(ROOT / name, self.root / name)

    def run_checker(self):
        return subprocess.run(
            [sys.executable, "-B", str(self.root / "checks/project_contracts.py")],
            capture_output=True, text=True, check=False,
        )

    def replace(self, file, old, new):
        path = self.root / file
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1))

    def assert_rejected(self, diagnostic):
        result = self.run_checker()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(diagnostic, result.stdout)

    def test_current_sources_pass(self):
        result = self.run_checker()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_helper_edit_fails(self):
        path = self.root / "Sources/MacOptimizer/Devices/ChargeCore.swift"
        with path.open("a") as stream:
            stream.write("\n// Unintentional byte change\n")
        self.assert_rejected("ChargeCore.swift 已缺失或变动")

    def test_renamed_ui_identifier_fails(self):
        self.replace("Sources/MacOptimizer/Monitor/MonitorSections.swift",
                     '.accessibilityIdentifier("monitor.verdict")',
                     '.accessibilityIdentifier("monitor.health")')
        self.assert_rejected("monitor.verdict 的字面量声明已缺失或改名")

    def test_new_ui_identifier_passes(self):
        path = self.root / "Sources/MacOptimizer/NewBadge.swift"
        path.write_text(
            'import SwiftUI\n'
            'struct NewBadge: View {\n'
            '    var body: some View { Text("新状态").accessibilityIdentifier("monitor.extra") }\n'
            '}\n'
        )
        result = self.run_checker()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_inconsistent_macos_version_fails(self):
        self.replace("Package.swift", ".macOS(.v13)", ".macOS(.v14)")
        self.assert_rejected("Info.plist=13.0，Package.swift=14.0")


if __name__ == "__main__":
    unittest.main()
