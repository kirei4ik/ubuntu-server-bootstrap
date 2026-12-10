import importlib.util
import pathlib
import unittest

path = pathlib.Path(__file__).resolve().parents[1] / "roles/ai_devops_access/files/check_effective_ssh.py"
spec = importlib.util.spec_from_file_location("policy", path)
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)

class PolicyTests(unittest.TestCase):
    def test_valid(self):
        self.assertEqual(policy.check("\n".join(k + " " + v for k, v in policy.EXPECTED.items())), [])
    def test_missing(self):
        self.assertEqual(set(policy.check("")), set(policy.EXPECTED))
    def test_unsafe(self):
        for key in policy.EXPECTED:
            values = dict(policy.EXPECTED)
            values[key] = "unexpected"
            self.assertIn(key, policy.check("\n".join(k + " " + v for k, v in values.items())))
if __name__ == "__main__":
    unittest.main()
