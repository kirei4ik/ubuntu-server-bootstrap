#!/usr/bin/env bash
# Integration test for a disposable systemd-based Ubuntu VM ONLY.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${RSYSLOG_TEST_DISPOSABLE_VM:-}" != "yes" ]]; then
    echo "Set RSYSLOG_TEST_DISPOSABLE_VM=yes only on a disposable Ubuntu VM." >&2
    exit 2
fi
if [[ $EUID -ne 0 ]]; then
    echo "Run the test as root on a disposable Ubuntu VM." >&2
    exit 2
fi

export ANSIBLE_NOCOLOR=1
play=(ansible-playbook -i localhost, -c local playbook_bootstrap_prepare.yaml --tags rsyslog)
default_conf=/etc/rsyslog.d/50-default.conf
conf=/etc/rsyslog.conf
work=$(mktemp -d)
invalid=/etc/rsyslog.d/99-bootstrap-regression-invalid.conf
[[ ! -e "$invalid" ]]
trap 'rm -f -- "$invalid"; rm -rf -- "$work"' EXIT
test -f "$default_conf"
sha256sum "$default_conf" > "$work/default.sha"

"${play[@]}"
rsyslogd -N1
systemctl is-active --quiet rsyslog
[[ -z "$(ss -H -lntup 'sport = :514')" ]]
sha256sum -c "$work/default.sha"

marker="bootstrap-rsyslog-test-$(date +%s%N)"
logger -t bootstrap-rsyslog "$marker"
for _ in {1..15}; do
    if grep -Fq -- "$marker" /var/log/syslog; then break; fi
    sleep 1
done
# Catch duplicate writes, including asynchronous writes.
sleep 2
[[ "$(grep -Fc -- "$marker" /var/log/syslog)" == 1 ]]

# Idempotence includes handler stability (no rsyslog restart).
pid=$(systemctl show -p MainPID --value rsyslog)
"${play[@]}" | tee "$work/repeat.log"
grep -Eq 'localhost[[:space:]]*:.*changed=0([[:space:]]|$)' "$work/repeat.log"
[[ "$pid" == "$(systemctl show -p MainPID --value rsyslog)" ]]
sha256sum -c "$work/default.sha"

# Force a candidate change. An invalid include must prevent replacement and restart.
printf '\n# bootstrap regression marker\n' >> "$conf"
sha256sum "$conf" > "$work/before.sha"
printf 'module(load="bootstrap-test-nonexistent-module")\n' > "$invalid"
if "${play[@]}" > "$work/invalid.log" 2>&1; then
    cat "$work/invalid.log"
    echo "ERROR: invalid candidate was accepted" >&2
    exit 1
fi
cat "$work/invalid.log"
sha256sum -c "$work/before.sha"
[[ "$pid" == "$(systemctl show -p MainPID --value rsyslog)" ]]
systemctl is-active --quiet rsyslog
rm -f -- "$invalid"
"${play[@]}"
rsyslogd -N1
sha256sum -c "$work/default.sha"
echo "rsyslog integration checks passed"
