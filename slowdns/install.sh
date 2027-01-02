#!/bin/bash
set -Eeuo pipefail
umask 077
[[ $EUID == 0 && $(uname -m) == x86_64 ]]
D=/etc/nf-slowdns
B=/usr/local/bin/nf-dnstt
M=/usr/local/sbin/nf-slowdns
S=/usr/bin/m-sshovpn
U=/etc/systemd/system/nf-slowdns.service
host=$(cat /etc/xray/domain)
ip=$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<NF;i++) if($i=="src"){print $(i+1);exit}}')
[[ $ip =~ ^[0-9.]+$ && $ip != 127.* && $host == *.* ]]
zone=ns.${host#*.}
backend=22
if [[ -s $D/settings ]]; then read -r _ zone backend <"$D/settings"; fi
[[ $backend == 22 || $backend == 69 ]]
printf '\033[100;33m   NF SLOWDNS / UDP 53   \033[0m\n'
echo " Bind $ip UDP 53 -> SSH $backend"
echo " DNS delegation  $zone. NS $host."
read -rp " Tunnel domain [$zone] (0 Back) > " value
[[ $value != 0 ]] || exit 0
zone=${value:-$zone}
zone=${zone%.}
python3 -I - "$zone" "$host" "$backend" "$ip" <<'CHECK'
import re,sys,socket,subprocess,ipaddress
zone,host,port,addr=sys.argv[1:]
for n in (zone,host):
    if not 3<=len(n)<=253 or '.' not in n or not all(re.fullmatch('[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?',v) for v in n.split('.')):
        sys.exit('Invalid DNS name')
if host.lower()==zone.lower() or host.lower().endswith('.'+zone.lower()):
    sys.exit('Use a delegation separate from the server hostname')
ipaddress.IPv4Address(addr)
with socket.create_connection(('127.0.0.1',int(port)),3) as s:
    if not s.recv(128).startswith(b'SSH-'): sys.exit('Missing SSH banner')
for line in subprocess.check_output(['ss','-Hlunp','sport = :53'],text=True).splitlines():
    local=line.split()[3].rsplit(':',1)[0]
    if local in (addr,'0.0.0.0','*','[::]') and '"nf-dnstt"' not in line:
        sys.exit('UDP 53 already in use: '+line)
CHECK
if iptables -t nat -S PREROUTING | grep -E -- '-p udp .*--dport 53( |:)' ; then
    echo 'Review existing UDP 53 NAT before installation'; exit 1
fi
echo " Required NS  $zone. -> $host."
printf ' [\033[36m•1\033[0m] Install / update SlowDNS\n [\033[31m•0\033[0m] Back\n'
read -rp ' Select > ' choice
[[ $choice == 1 ]] || exit 0
backup=$(mktemp -d /root/nf-slowdns.XXXXXXXX)
echo " Backup $backup"
for file in "$B" "$M" "$S" "$U" "$D/settings"; do
    if [[ -f $file ]]; then cp -a "$file" "$backup/"; fi
done
work=$(mktemp -d /root/nf-build.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
python3 -I - "$S" <<'PATCH'
import sys
from pathlib import Path
s=Path(sys.argv[1]).read_text()
if '18) /usr/local/sbin/nf-slowdns' not in s:
    if '•18' in s or '\n18)' in s: sys.exit('Menu 18 already taken')
    i=s.index('echo -e " [\\e[31m•0')
    s=s[:i]+'if [[ -x /usr/local/sbin/nf-slowdns ]]; then\necho -e " [\\e[36m•18\\e[0m] SlowDNS UDP 53"\nfi\n'+s[i:]
    s=s.replace('case $opt in','case $opt in\n18) /usr/local/sbin/nf-slowdns; exec bash /usr/bin/m-sshovpn ;;',1)
if '18) /usr/local/sbin/nf-slowdns' not in s: sys.exit('Unsupported menu')
Path('ssh-menu').write_text(s)
PATCH
bash -n ssh-menu
cat >manager <<'MANAGER'
#!/bin/bash
set -eu
cd /etc/nf-slowdns
while true; do
    read -r ip zone port <settings
    dest=OpenSSH
    [[ $port != 69 ]] || dest=Dropbear
    printf '\n\033[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m\n\033[100;33m        NF SLOWDNS / UDP 53           \033[0m\n'
    printf ' Domain  %s\n Server  %s\n Route   %s:53 -> \033[32m%s %s\033[0m\n' "$zone" "$(cat /etc/xray/domain)" "$ip" "$dest" "$port"
    printf ' [\033[36m•1\033[0m] Show public key and DNS records\n [\033[36m•2\033[0m] OpenSSH 22\n [\033[36m•3\033[0m] Dropbear 69\n [\033[36m•4\033[0m] Service status\n [\033[36m•5\033[0m] Restart SlowDNS\n [\033[31m•0\033[0m] Back\n'
    read -rp ' Select > ' n
    case $n in
    0) exit 0 ;;
    1) echo " NS  $zone. -> $(cat /etc/xray/domain)."; printf ' Public key  '; cat server.pub; echo ;;
    4) systemctl status nf-slowdns --no-pager || true; ss -Hlunp 'sport = :53' ;;
    2|3|5)
        new=$port
        if [[ $n == 2 ]]; then new=22; elif [[ $n == 3 ]]; then new=69; fi
        if ! timeout 4 bash -c 'read -r line </dev/tcp/127.0.0.1/$1 && [[ $line == SSH-* ]]' bash "$new"; then echo 'SSH unavailable'; continue; fi
        printf ' Restart disconnects SlowDNS sessions\n [\033[36m•1\033[0m] Apply\n [\033[31m•0\033[0m] Back\n'
        read -rp ' Select > ' ok
        [[ $ok == 1 ]] || continue
        printf '%s %s %s\n' "$ip" "$zone" "$new" >settings
        if ! systemctl restart nf-slowdns || ! sleep 2 || ! systemctl is-active --quiet nf-slowdns; then
            printf '%s %s %s\n' "$ip" "$zone" "$port" >settings
            systemctl restart nf-slowdns
            echo 'Previous route restored'
        fi ;;
    esac
done
MANAGER
bash -n manager
if [[ ! -x $B ]]; then
    [[ $(df -Pk . | awk 'END{print $4}') -gt 900000 ]] || { echo 'Need 900 MB free to build'; exit 1; }
    curl -fsSL --retry 2 https://www.bamsoftware.com/software/dnstt/dnstt-20260501.zip -o dns.zip
    echo 'a7b21d3d787570d9127643e360e150d2da7b33aa8039d0546a04dcfe8ee1864f  dns.zip' | sha256sum -c -
    curl -fsSL --retry 2 https://go.dev/dl/go1.27.5.linux-amd64.tar.gz -o go.tar.gz
    echo '174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91  go.tar.gz' | sha256sum -c -
    tar -xzf go.tar.gz
    python3 -I -m zipfile -e dns.zip .
    (cd dnstt-20260501/dnstt-server
     export GOPATH="$work/modules" GOCACHE="$work/cache" GOMAXPROCS=2 CGO_ENABLED=0
     "$work/go/bin/go" build -mod=readonly -trimpath -o "$work/server" .)
    install -m 755 server "$B"
fi
if ! id nfdnstt >/dev/null 2>&1; then
    useradd --system --user-group --no-create-home --shell /usr/sbin/nologin nfdnstt
elif [[ ! -f $D/server.key || $(id -u nfdnstt) == 0 ]]; then echo 'Unexpected nfdnstt user'; exit 1; fi
install -d -m 750 -g nfdnstt "$D"
if [[ ! -e $D/server.key && ! -e $D/server.pub ]]; then
    "$B" -gen-key -privkey-file server.key -pubkey-file server.pub
    install -m 640 -g nfdnstt server.key server.pub "$D/"
fi
test -s "$D/server.key" && test -s "$D/server.pub" || exit 1
printf '%s %s %s\n' "$ip" "$zone" "$backend" >settings
install -m 640 -g nfdnstt settings "$D/settings"
cat >start <<'START'
set -eu
read -r ip zone port <settings
exec /usr/local/bin/nf-dnstt -mtu 512 -udp "$ip:53" -privkey-file server.key "$zone" "127.0.0.1:$port"
START
install -m 640 -g nfdnstt start "$D/start"
cat >unit <<'UNIT'
[Unit]
Description=NETWORKFREE SlowDNS UDP 53
Wants=network-online.target
After=network-online.target ssh.service dropbear.service
[Service]
User=nfdnstt
Group=nfdnstt
WorkingDirectory=/etc/nf-slowdns
ExecStart=/bin/bash /etc/nf-slowdns/start
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT
install -m 644 unit "$U"
systemctl daemon-reload
if ! systemctl restart nf-slowdns || ! sleep 2 || ! systemctl is-active --quiet nf-slowdns; then
    journalctl -u nf-slowdns -n 12 --no-pager
    systemctl stop nf-slowdns
    if [[ -s $backup/settings && -s $backup/nf-slowdns.service ]]; then
        cp -a "$backup/settings" "$D/"
        cp -a "$backup/nf-slowdns.service" "$U"
        systemctl daemon-reload
        systemctl restart nf-slowdns
    fi
    exit 1
fi
systemctl enable nf-slowdns
install -m 755 manager "$M"
install -m 755 ssh-menu "$S"
echo " SSH menu 18 | UDP $ip:53 | NS $zone. -> $host."
printf ' Public key  '
cat "$D/server.pub"
echo
