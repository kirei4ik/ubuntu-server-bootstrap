#!/usr/bin/env python3
"""Check effective sshd -T -C output; never modifies SSH."""
import sys

EXPECTED = {
    "authenticationmethods": "publickey",
    "pubkeyauthentication": "yes",
    "passwordauthentication": "no",
    "kbdinteractiveauthentication": "no",
    "authorizedkeysfile": "/etc/ai-devops/authorized_keys",
    "authorizedkeyscommand": "none",
    "trustedusercakeys": "none",
    "forcecommand": "/usr/local/libexec/ai-devops/dispatcher.py",
    "disableforwarding": "yes",
    "permittunnel": "no",
    "permittty": "no",
    "permituserrc": "no",
    "permituserenvironment": "no",
}

def check(output):
    values = {}
    for line in output.splitlines():
        parts = line.split(maxsplit=1)
        if len(parts) == 2:
            values[parts[0]] = parts[1]
    return [key for key, expected in EXPECTED.items() if values.get(key) != expected]

if __name__ == "__main__":
    failures = check(sys.stdin.read())
    if failures:
        print("Missing or unexpected effective settings: " + ", ".join(failures), file=sys.stderr)
        sys.exit(1)
