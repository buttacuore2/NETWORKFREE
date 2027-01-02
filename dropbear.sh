#!/bin/bash
# NETWORKFREE Dropbear stage. Run from an OpenSSH management session.
set -euo pipefail
umask 022
[[ $EUID == 0 && -x /usr/sbin/dropbear ]] || { echo "Root and dropbear-bin required"; exit 1; }
systemctl is-active --quiet ssh || { echo "Keep OpenSSH active before configuring Dropbear"; exit 1; }
for port in 69 109 143; do
    listeners=$(ss -Hlnpt "sport = :$port")
    if [[ -n "$listeners" ]] && grep -vF '"dropbear"' <<< "$listeners"; then
        echo "TCP $port is in use by another service. No changes made." >&2
        exit 1
    fi
done
unit=/etc/systemd/system/dropbear.service
if [[ -e $unit || -L $unit ]]; then
    grep -q '^# NETWORKFREE managed$' "$unit" || { echo "Inspect existing local unit $unit first"; exit 1; }
fi
backup=$(mktemp -d /root/networkfree-dropbear.XXXXXXXX)
echo "Dropbear backup: $backup"
cp -a /etc/default/dropbear "$backup/default"
if [[ -f $unit ]]; then cp -a "$unit" "$backup/local.service"; fi
systemctl cat dropbear > "$backup/previous-unit.txt"
banner=''
if [[ -s /etc/issue.net ]]; then banner='-b /etc/issue.net'; fi
# Stop the old daemon while systemd still has its original unit and PID tracking.
systemctl stop dropbear.service
for port in 69 109 143; do
    rows=$(ss -Hlnpt "sport = :$port")
    if [[ -n $rows ]]; then
        echo "Listener remains after stop. Inspect it from OpenSSH before retrying." >&2
        echo "$rows" >&2
        systemctl start dropbear.service || true
        exit 1
    fi
done
cat > "$unit" <<UNIT
# NETWORKFREE managed
[Unit]
Description=NETWORKFREE Dropbear SSH
After=network.target

[Service]
Type=simple
ExecStart=/usr/sbin/dropbear -EF -p 127.0.0.1:69 -p 109 -p 143 -W 65536 $banner
KillMode=process
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
fail() {
    journalctl -u dropbear.service -n 20 --no-pager >&2 || true
    if [[ -f "$backup/local.service" ]]; then
        cp -a "$backup/local.service" "$unit"
    else
        rm -f "$unit"
    fi
    systemctl daemon-reload
    if systemctl is-failed --quiet dropbear.service; then systemctl reset-failed dropbear.service; fi
    systemctl restart dropbear.service || true
    echo "Dropbear configuration reverted. Check service status." >&2
    exit 1
}
systemctl daemon-reload || fail
if systemctl is-failed --quiet dropbear.service; then systemctl reset-failed dropbear.service; fi
systemctl restart dropbear.service || fail
sleep 2
systemctl is-active --quiet dropbear.service || fail
main_pid=$(systemctl show dropbear.service -p MainPID --value) || fail
[[ $main_pid =~ ^[1-9][0-9]*$ ]] || fail
for port in 69 109 143; do
    rows=$(ss -Hlnpt "sport = :$port") || fail
    if [[ -z $rows ]] || grep -vF "\"dropbear\",pid=$main_pid," <<< "$rows"; then
        echo "Expected Dropbear PID $main_pid on TCP $port" >&2
        fail
    fi
    if [[ $port == 69 ]] && grep -vF '127.0.0.1:69 ' <<< "$rows"; then
        echo "TCP 69 must be loopback-only" >&2
        fail
    fi
    echo "$rows"
done
systemctl enable dropbear.service
echo "Dropbear ready on local 69 and TCP 109, 143."
