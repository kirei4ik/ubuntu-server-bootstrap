import os
import pathlib
import subprocess
import sys
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "roles/ai_devops_access/files/dispatcher.py"

class DispatcherTests(unittest.TestCase):
    def invoke(self, command):
        return subprocess.run([sys.executable, "-I", str(SCRIPT)],
            env={**os.environ, "SSH_ORIGINAL_COMMAND": command},
            capture_output=True, timeout=15)
    def test_denied(self):
        for command in ("", "bash", "system-info; id", "system-info --help", "sudo -i", "internal-sftp"):
            self.assertEqual(self.invoke(command).returncode, 126)
    def test_system_info(self):
        result = self.invoke("system-info")
        self.assertEqual(result.returncode, 0)
        self.assertTrue(result.stdout)
if __name__ == "__main__":
    unittest.main()
