#!/bin/bash
# NETWORKFREE v1.0.0, fresh Ubuntu 20.04 x86_64 only.
set -euo pipefail
umask 022
[[ $EUID == 0 && -t 0 ]] || { echo "Run from an interactive root shell."; exit 1; }
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 20.04 && $(uname -m) == x86_64 ]] || {
    echo "This installer targets Ubuntu 20.04 x86_64."; exit 1
}
for path in /etc/xray/config.json /etc/xray/xray.crt /etc/xray/xray.key /etc/nginx/conf.d/xray.conf /root/log-install.txt; do
    if [[ -e $path || -L $path ]]; then
        echo "Existing installation detected at $path. Stopping."
        exit 1
    fi
done
echo "Fresh host only. Changes SSH, PAM, DNS and swap, disables IPv6 and removes UFW/firewalld."
echo "Use IPv4 SSH and keep console access. No automatic reboot."
read -rp "Type INSTALL to continue: " answer
[[ $answer == INSTALL ]] || exit 1
cd /root
work=$(mktemp -d /root/networkfree-install.XXXXXXXX)
log=$(mktemp /root/networkfree-install.XXXXXXXX.log)
echo "Private log: $log"
if ! command -v script >/dev/null; then
    apt-get update && apt-get install -y util-linux || exit 1
fi
cat > "$work/run.sh" <<'RUN'
#!/bin/bash
set -eo pipefail
umask 022
cd /root
rev=6f74f6f1163695c76285ab5b7f44015211a6c289
setup=$(dirname "$0")/setup1.sh
sysctl -w net.ipv6.conf.all.disable_ipv6=1
sysctl -w net.ipv6.conf.default.disable_ipv6=1
apt-get update
apt-get install -y bzip2 gzip coreutils screen curl unzip wget ca-certificates util-linux
curl -fsSL --retry 2 --max-time 120 "https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/$rev/setup1.sh" -o "$setup"
test -s "$setup"
# Freeze project URLs in the top-level script and its downloaded stages.
sed -i -e 's/\r$//' -e "s|refs/heads/main|$rev|g" \
    -e '/^echo "Auto reboot in 40 seconds/d' -e '/^sleep 40$/d' \
    -e 's/^reboot$/echo "Installation complete. Reboot manually after checking services."/' \
    -e "/^    bash -n /i\\    sed -i 's|buttacuore2/NETWORKFREE/refs/heads/main/|buttacuore2/NETWORKFREE/$rev/|g' \"\$stage\"" "$setup"
bash -n "$setup"
exec bash "$setup"
RUN
status=0
script -q -e -f -c "bash $work/run.sh" "$log" || status=$?
printf '\nInstaller exit code: %s\nPrivate log: %s\n' "$status" "$log"
if (( status != 0 )); then
    echo "Installation stopped. Inspect the log before retrying."
fi
exit "$status"
