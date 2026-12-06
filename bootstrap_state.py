#!/usr/bin/env python3
"""Read and write bootstrap checkpoint data without executing its contents."""

import json
import os
import sys
import tempfile

KEYS = (
    "SERVER_ADDRESS",
    "SERVER_PORT",
    "ROOT_USER",
    "ROOT_PASSWORD",
    "SERVER_HOSTNAME",
    "PRIMARY_USER",
    "PRIMARY_KEY",
    "USERS_YAML",
    "USERS_SUMMARY",
    "FIREWALL_RULES",
    "FIREWALL_SUMMARY",
    "BOOTSTRAP_STEP",
)


def save(path: str, values: list[str]) -> None:
    if len(values) != len(KEYS):
        raise ValueError(f"expected {len(KEYS)} values, got {len(values)}")
    directory = os.path.dirname(path) or "."
    payload = {key: value for key, value in zip(KEYS, values)}
    fd, temporary = tempfile.mkstemp(prefix=".state.", dir=directory, text=True)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as state_file:
            json.dump(payload, state_file, ensure_ascii=False)
            state_file.write("\n")
        os.replace(temporary, path)
    except Exception:
        os.unlink(temporary)
        raise


def load(path: str) -> None:
    with open(path, encoding="utf-8") as state_file:
        payload = json.load(state_file)
    for key in KEYS:
        sys.stdout.write(str(payload.get(key, "")))
        sys.stdout.write("\0")


def main() -> int:
    if len(sys.argv) < 3 or sys.argv[1] not in {"save", "load"}:
        print("usage: bootstrap_state.py save|load path [values...]", file=sys.stderr)
        return 2
    if sys.argv[1] == "save":
        save(sys.argv[2], sys.argv[3:])
    else:
        load(sys.argv[2])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
