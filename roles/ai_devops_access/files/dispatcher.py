#!/usr/bin/python3 -I
"""Unprivileged, fixed-command diagnostic dispatcher."""
import os
import subprocess
import sys
import syslog

COMMANDS = {
    "system-info": ("/usr/bin/uname", "-srmo"),
    "memory-status": ("/usr/bin/free", "-m"),
    "disk-status": ("/usr/bin/df", "-h", "-l"),
    "uptime": ("/usr/bin/uptime",),
}
def main():
    operation = os.environ.get("SSH_ORIGINAL_COMMAND", "")
    if operation not in COMMANDS:
        syslog.syslog(syslog.LOG_WARNING, "ai-devops denied operation")
        return 126
    syslog.syslog(syslog.LOG_INFO, "ai-devops operation=" + operation)
    try:
        result = subprocess.run(COMMANDS[operation], stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=10,
            env={"PATH": "/usr/bin:/bin", "LANG": "C"}, cwd="/")
        sys.stdout.buffer.write(result.stdout[:65536])
        syslog.syslog(syslog.LOG_INFO, "ai-devops result=" + str(result.returncode))
        return result.returncode
    except (OSError, subprocess.TimeoutExpired):
        return 1
if __name__ == "__main__":
    sys.exit(main())
