#!/bin/bash
set -Eeuo pipefail
umask 077
[[ $EUID == 0 && $(uname -m) == x86_64 ]]
D=/etc/nf-hysteria
P=/usr/local/sbin/nf-ports.py
test -s "$P"
test -s /usr/bin/m-sshovpn
host=$(cat /etc/xray/domain)
openssl x509 -in /etc/xray/xray.crt -noout -checkend 0
openssl verify -verify_hostname "$host" -untrusted /etc/xray/xray.crt /etc/xray/xray.crt
tmp=$(mktemp -d /root/nf-hy.XXXXXXXX)
echo "Backup $tmp"
for unit in nf-hysteria nf-hy-range; do if [[ -f /etc/systemd/system/$unit.service ]]; then cp -a /etc/systemd/system/$unit.service "$tmp/"; fi; done
cp -a /usr/bin/m-sshovpn "$P" "$tmp/"
if [[ -d $D ]]; then cp -a "$D" "$tmp/"; fi
printf '\033[100;33m    NF UDP HYSTERIA    \033[0m\n [\033[36m•1\033[0m] Hysteria 1.3.5\n [\033[36m•2\033[0m] Hysteria 2.14.1\n [\033[31m•0\033[0m] Back\n'
read -rp ' Select > ' v
case $v in
1) tag=v1.3.5; sum=41dc8bc3fff6fc1f031666eb294f10b481b80b66229d7c6aca88398d0fba839d ;;
2) tag=app/v2.14.1; sum=365d2ad2c8c3c5318930ed85f9ed2c204154af4159da327d44253f66fc200115 ;;
0) exit 0 ;;
*) exit 1 ;;
esac
printf ' [\033[36m•1\033[0m] UDP 36712 only\n [\033[36m•2\033[0m] UDP 20000-50000 (IPv4)\n [\033[31m•0\033[0m] Back\n'
read -rp ' Select > ' mode
[[ $mode != 0 ]] || exit 0
[[ $mode == 1 || $mode == 2 ]]
wan=$(ip -4 route get 1.1.1.1 | awk '/dev/{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1);exit}}')
[[ $wan =~ ^[a-zA-Z0-9_.-]+$ ]]
udp_ports=$(python3 -I "$P" udp)
[[ -n $udp_ports ]]
for n in $udp_ports; do
    if ((n==36712 || (mode==2 && n>=20000 && n<=50000))); then echo "OpenVPN UDP conflict $n"; exit 1; fi
done
if [[ -n $(ss -Hlun 'sport = :36712') ]] && ! systemctl is-active --quiet nf-hysteria; then echo 'UDP 36712 occupied'; exit 1; fi
if [[ $mode == 2 ]]; then
    ss -Hlun | awk '$4 !~ /^(127\.|\[::1\])/ {n=split($4,a,":");p=a[n]+0;if(p>=20000 && p<=50000 && p!=36712){print "UDP conflict",p;err=1}} END{exit err}'
fi
read -rsp ' Optional obfs (Enter for none) > ' obfs
echo
curl -fsSL --retry 2 "https://github.com/HyNetworks/hysteria/releases/download/$tag/hysteria-linux-amd64" -o "$tmp/hy"
echo "$sum  $tmp/hy" | sha256sum -c -
python3 -I - "$tmp" <<'PY'
from pathlib import Path
import sys
d=Path(sys.argv[1])
p=d/'m-sshovpn'
s=p.read_text()
if '•17' not in s:
    i=s.index('echo -e " [\\e[31m•0')
    s=s[:i]+'echo -e " [\\e[36m•17\\e[0m] UDP Hysteria"\n'+s[i:]
    s=s.replace('case $opt in','case $opt in\n17) /usr/local/sbin/nf-hy-menu; exec bash /usr/bin/m-sshovpn ;;',1)
assert '17) /usr/local/sbin/nf-hy-menu' in s
(d/'menu').write_text(s)
s=(d/'nf-ports.py').read_text()
if 'NF Hysteria conflict' not in s:
    i=s.index('        values=d[i]')+len('        values=d[i]')
    s=s[:i]+"""
        if proto == 'udp' and os.path.isfile('/etc/nf-hysteria/mode'):
            with open('/etc/nf-hysteria/mode') as f:
                hopping = f.read().strip() == '2'
            if any(n == 36712 or (hopping and 20000 <= n <= 50000) for n in values):
                raise ValueError('NF Hysteria conflict')"""+s[i:]
(d/'ports.py').write_text(s)
PY
bash -n "$tmp/menu"
python3 -I -m py_compile "$tmp/ports.py"
if id nfhy >/dev/null 2>&1; then
    [[ -f $D/version && $(id -u nfhy) != 0 ]] || exit 1
else useradd --system --user-group --no-create-home --shell /usr/sbin/nologin nfhy; fi
install -d -m 750 -g nfhy "$D" "$D/users"
install -m 755 "$tmp/hy" /usr/local/bin/nf-hysteria
cat >"$D/auth" <<'AUTH'
#!/usr/bin/python3 -I
import hashlib,hmac,pwd,re,sys,time
from pathlib import Path
u,_,token=sys.argv[2].partition(':')
if not re.fullmatch('[a-zA-Z0-9_][a-zA-Z0-9_.-]*',u) or not token:
    sys.exit(1)
try:
    uid,end,digest=(Path(__file__).parent/'users'/u).read_text().split()
    if int(uid)>=1000 and pwd.getpwnam(u).pw_uid==int(uid) and time.time()<int(end) and hmac.compare_digest(hashlib.sha256(token.encode()).hexdigest(),digest):
        print(u)
        sys.exit(0)
except (KeyError,ValueError,OSError):
    pass
sys.exit(1)
AUTH
chown root:nfhy "$D/auth"
chmod 750 "$D/auth"
cat > /usr/local/sbin/nf-hy-menu <<'MENU'
#!/bin/bash
set -eu
umask 077
cd /etc/nf-hysteria
while true; do
    printf '\n\033[100;33m    NF UDP HYSTERIA    \033[0m\n'
    echo " Host $(cat /etc/xray/domain) | Version $(cat version)"
    if [[ $(cat mode) == 2 ]]; then echo ' UDP 20000-50000 -> 36712'; else echo ' UDP 36712'; fi
    printf ' [\033[36m•1\033[0m] Issue / rotate user token\n [\033[36m•2\033[0m] Revoke at next login\n [\033[36m•3\033[0m] List issued accounts\n [\033[36m•4\033[0m] Service status\n [\033[31m•0\033[0m] Back\n'
    read -rp ' Select > ' a
    case $a in
    0) exit ;;
    1|2)
        read -rp ' SSH username > ' u
        [[ $u =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || continue
        if [[ $a == 2 ]]; then rm -f -- "users/$u"; continue; fi
        uid=$(id -u "$u") || continue
        ((uid>=1000 && uid<65534)) || continue
        read -rp ' Valid days (1-365) > ' days
        [[ $days =~ ^[1-9][0-9]{0,2}$ ]] && ((days<=365)) || continue
        end=$(($(date +%s)+days*86400))
        expiry=$(getent shadow "$u" | cut -d: -f8)
        if [[ $expiry =~ ^[0-9]+$ ]] && ((expiry*86400<end)); then end=$((expiry*86400)); fi
        if ((end<=$(date +%s))); then echo Expired; continue; fi
        token=$(openssl rand -hex 20)
        digest=$(printf %s "$token" | sha256sum | cut -d' ' -f1)
        tmp=$(mktemp)
        printf '%s %s %s\n' "$uid" "$end" "$digest" >"$tmp"
        install -m 640 -g nfhy "$tmp" "users/$u"
        rm -f "$tmp"
        printf ' Auth (save now)  %s:%s\n' "$u" "$token"
        date -d "@$end"
        ;;
    3) ls -1 users ;;
    4) systemctl status nf-hysteria --no-pager || true ;;
    esac
done
MENU
chmod 755 /usr/local/sbin/nf-hy-menu
printf '%s\n' "$mode" >"$D/mode"
printf '%s\n' "$v" >"$D/version"
OBFS="$obfs" python3 -I - "$v" >"$D/server.json" <<'CONFIG'
import os,sys,json
base='/etc/nf-hysteria/'
tls=dict(cert=base+'crt',key=base+'key')
cmd=base+'auth'
o=os.environ['OBFS']
c=dict(listen=':36712')
if sys.argv[1]=='1':
    c.update(tls,up_mbps=1000,down_mbps=1000,auth=dict(mode='external',config=dict(cmd=cmd)))
    if o: c.update(obfs=o)
else:
    c.update(tls=tls,auth=dict(type='command',command=cmd),bandwidth=dict(up='1 gbps',down='1 gbps'))
    if o: c.update(obfs=dict(type='salamander',salamander=dict(password=o)))
json.dump(c,sys.stdout)
CONFIG
unset obfs
chown root:nfhy "$D/server.json"
chmod 640 "$D/server.json"
cat >/etc/systemd/system/nf-hysteria.service <<'UNIT'
[Unit]
Description=NETWORKFREE Hysteria
After=network-online.target nf-public-ports.service
Wants=network-online.target
[Service]
User=nfhy
Group=nfhy
ExecStartPre=+/usr/bin/install -g nfhy -m 640 /etc/xray/xray.crt /etc/nf-hysteria/crt
ExecStartPre=+/usr/bin/install -g nfhy -m 640 /etc/xray/xray.key /etc/nf-hysteria/key
ExecStart=/usr/local/bin/nf-hysteria server -c /etc/nf-hysteria/server.json
StandardOutput=journal
StandardError=journal
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectHome=true
PrivateTmp=true
ProtectSystem=full
[Install]
WantedBy=multi-user.target
UNIT
if [[ $v == 1 ]]; then sed -i "s/StandardOutput=journal/StandardOutput=null/;s/StandardError=journal/StandardError=null/" /etc/systemd/system/nf-hysteria.service; fi
chmod 644 /etc/systemd/system/nf-hysteria.service
install -d /etc/letsencrypt/renewal-hooks/deploy
cat >/etc/letsencrypt/renewal-hooks/deploy/zz-nf-hysteria <<'HOOK'
#!/bin/bash
systemctl try-restart nf-hysteria.service
HOOK
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/zz-nf-hysteria
if systemctl is-active --quiet nf-hy-range; then systemctl stop nf-hy-range; fi
cat >/etc/systemd/system/nf-hy-range.service <<UNIT
[Unit]
Description=NETWORKFREE Hysteria IPv4 UDP range
After=network-online.target netfilter-persistent.service nf-hysteria.service
Requires=nf-hysteria.service
PartOf=nf-hysteria.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/iptables -w -t nat -A PREROUTING -i $wan -m addrtype --dst-type LOCAL -p udp --dport 20000:50000 -m comment --comment nf-hy -j REDIRECT --to-ports 36712
ExecStop=/usr/sbin/iptables -w -t nat -D PREROUTING -i $wan -m addrtype --dst-type LOCAL -p udp --dport 20000:50000 -m comment --comment nf-hy -j REDIRECT --to-ports 36712
[Install]
WantedBy=multi-user.target
UNIT
chmod 644 /etc/systemd/system/nf-hy-range.service
systemctl daemon-reload
systemctl enable nf-hysteria
systemctl restart nf-hysteria
sleep 2
systemctl is-active nf-hysteria
ss -Hlun 'sport = :36712' | grep 36712
install -m 755 "$tmp/ports.py" "$P"
install -m 755 "$tmp/menu" /usr/bin/m-sshovpn
if [[ $mode == 2 ]]; then systemctl enable --now nf-hy-range; else systemctl disable nf-hy-range; fi
echo "Ready. SSH menu 17. Backup $tmp"
