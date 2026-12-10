#!/usr/bin/env python3
"""Validate and render root-managed OpenSSH authorized keys."""
import base64
import ipaddress
import json
import re
import struct
import sys

def render(identities):
    if not isinstance(identities, list) or not identities:
        raise ValueError("nonempty identities required")
    seen = set()
    names = set()
    lines = []
    for identity in identities:
        name = identity["name"]
        if not re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", name) or name in names:
            raise ValueError("invalid or duplicate identity name")
        names.add(name)
        key = identity["public_key"].split()
        if len(key) < 2 or key[0] != "ssh-ed25519":
            raise ValueError("Ed25519 public key required")
        blob = base64.b64decode(key[1], validate=True)
        if len(blob) != 51 or blob[:19] != struct.pack(">I", 11) + b"ssh-ed25519" + struct.pack(">I", 32):
            raise ValueError("invalid Ed25519 blob")
        if blob in seen:
            raise ValueError("duplicate public key")
        seen.add(blob)
        sources = identity["allowed_ips"]
        if not isinstance(sources, list) or not sources:
            raise ValueError("nonempty IP allowlist required")
        networks = []
        for source in sources:
            if not isinstance(source, str) or "/" not in source or "%" in source:
                raise ValueError("explicit CIDR required")
            net = ipaddress.ip_network(source, strict=True)
            if net.prefixlen == 0:
                raise ValueError("unrestricted source prohibited")
            networks.append(str(net))
        lines.append('from="' + ",".join(networks) + '",restrict ssh-ed25519 ' + key[1] + " " + name)
    return "\n".join(lines) + "\n"

if __name__ == "__main__":
    try:
        sys.stdout.write(render(json.load(sys.stdin)))
    except (ValueError, KeyError, TypeError, AttributeError) as exc:
        sys.exit("Invalid identity configuration: " + str(exc))
