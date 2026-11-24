import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "native" / "Controller.swift"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "Requires macOS and Swift")
class NativeHelperTest(unittest.TestCase):
    def test_reports_permission_status_and_rejects_unknown_key(self):
        self.assertTrue(SOURCE.exists(), "Implement the macOS input helper")
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "helper"
            subprocess.run(["swiftc", str(SOURCE), "-o", str(executable)], check=True, capture_output=True, text=True)
            commands = '\n'.join((json.dumps({"type": "status"}), json.dumps({"type": "key", "code": "Unknown", "modifiers": []}))) + '\n'
            result = subprocess.run([str(executable)], input=commands, capture_output=True, text=True, timeout=10, check=True)
            replies = [json.loads(line) for line in result.stdout.splitlines()]
            self.assertIsInstance(replies[0]["accessibility"], bool)
            self.assertFalse(replies[1]["ok"])


if __name__ == "__main__":
    unittest.main()
