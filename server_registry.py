#!/usr/bin/env python3
"""Manage a local server registry without storing passwords or private keys."""

import argparse
import json
import os
import tempfile


def load(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as registry_file:
        return json.load(registry_file)


def save(path, servers):
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, mode=0o700, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".servers.", dir=directory, text=True)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as registry_file:
            json.dump(servers, registry_file, ensure_ascii=False, indent=2)
            registry_file.write("\n")
        os.replace(temporary, path)
    except Exception:
        os.unlink(temporary)
        raise


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=os.path.expanduser("~/.config/ubuntu-server-bootstrap/servers.json"))
    subparsers = parser.add_subparsers(dest="command", required=True)
    list_command = subparsers.add_parser("list")
    list_command.add_argument("--file", dest="sub_file")
    add = subparsers.add_parser("add")
    add.add_argument("--file", dest="sub_file")
    for name in ("name", "address", "user", "auth", "purpose", "profiles"):
        add.add_argument(f"--{name}", required=True)
    add.add_argument("--port", type=int, default=22)
    args = parser.parse_args()
    registry_file = args.sub_file or args.file
    servers = load(registry_file)
    if args.command == "list":
        print(json.dumps(servers, ensure_ascii=False, indent=2))
        return
    if not 1 <= args.port <= 65535:
        parser.error("port must be between 1 and 65535")
    if any(server["name"] == args.name for server in servers):
        parser.error(f"server already exists: {args.name}")
    servers.append({
        "name": args.name,
        "address": args.address,
        "port": args.port,
        "user": args.user,
        "auth": args.auth,
        "purpose": args.purpose,
        "profiles": [profile for profile in args.profiles.split(",") if profile],
    })
    save(registry_file, servers)


if __name__ == "__main__":
    main()
