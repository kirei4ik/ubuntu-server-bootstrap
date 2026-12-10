import base64
import importlib.util
import pathlib
import struct
import unittest

path = pathlib.Path(__file__).resolve().parents[1] / "roles/ai_devops_access/files/validate_identities.py"
spec = importlib.util.spec_from_file_location("identities", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

def identity():
    blob = struct.pack(">I", 11) + b"ssh-ed25519" + struct.pack(">I", 32) + bytes(range(32))
    return {"name": "runner", "public_key": "ssh-ed25519 " + base64.b64encode(blob).decode(), "allowed_ips": ["192.0.2.10/32", "2001:db8::1/128"]}

class IdentityTests(unittest.TestCase):
    def test_valid(self):
        self.assertTrue(module.render([identity()]).startswith('from="192.0.2.10/32,2001:db8::1/128",restrict '))
    def test_invalid_sources(self):
        for sources in ([], ["0.0.0.0/0"], ["::/0"], ["*"], ["192.0.2.10"], ['192.0.2.10/32"']):
            item = identity()
            item["allowed_ips"] = sources
            with self.assertRaises(ValueError):
                module.render([item])
    def test_duplicate(self):
        with self.assertRaises(ValueError):
            module.render([identity(), identity()])
    def test_empty(self):
        with self.assertRaises(ValueError):
            module.render([])
    def test_invalid_key(self):
        item = identity()
        item["public_key"] = "ssh-ed25519 AAAA"
        with self.assertRaises(ValueError):
            module.render([item])

if __name__ == "__main__":
    unittest.main()
