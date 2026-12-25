#!/bin/bash
# Validate a candidate in a path allowed by Ubuntu's rsyslog AppArmor profile.
# Never write into the active config or a file matching /etc/rsyslog.d/*.conf.
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: $0 candidate" >&2; exit 2; }
candidate=$(mktemp /etc/rsyslog.d/.bootstrap-validate.XXXXXX)
trap 'rm -f -- "$candidate"' EXIT
cp -- "$1" "$candidate"
/usr/sbin/rsyslogd -N1 -f "$candidate"
