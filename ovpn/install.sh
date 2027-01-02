#!/bin/bash
set -Eeuo pipefail
trap 'echo "OpenVPN installation stopped at line $LINENO" >&2' ERR
cd /root
[[ $EUID == 0 && -c /dev/net/tun && $(uname -m) == x86_64 ]]
source /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 20.04 ]]
host=$(cat /etc/xray/domain)
[[ $host =~ ^[A-Za-z0-9.-]+$ ]]
generate_profiles() (
    cd /etc/openvpn/nf3
    openssl verify -CAfile ca.crt -purpose sslserver -verify_hostname "$host" server.crt
    umask 077
    out=/root/nf-profiles
    install -d -m 700 "$out" "$out/mobile"
    saved=$(mktemp -d /root/nf-profiles-backup.XXXXXXXX)
    cp -a "$out/." "$saved/"
    echo "Previous profiles: $saved"
    tcp_default=1194
    udp_default=2200
    http_default=80
    tls_default=443
    if [[ -f /usr/local/sbin/nf-ports.py && -f /var/backups/networkfree443/current.json ]]; then
        if [[ -s /etc/openvpn/nf3/public-ports.json ]]; then
            tcp_list=$(python3 -I /usr/local/sbin/nf-ports.py tcp)
            udp_list=$(python3 -I /usr/local/sbin/nf-ports.py udp)
            tcp_default=${tcp_list%% *}
            udp_default=${udp_list%% *}
        fi
        http_list=$(python3 -I /usr/local/sbin/nf-ports.py ws)
        tls_list=$(python3 -I /usr/local/sbin/nf-ports.py tls)
        http_default=${http_list%% *}
        tls_default=${tls_list%% *}
    fi
    for mode in tcp udp tls ws wss; do
        proto=tcp-client
        port=$tcp_default
        note="Direct TCP"
        case $mode in
            udp) proto=udp; port=$udp_default; note="Direct UDP" ;;
            tls) port=$tls_default; note="Requires app TLS wrapping to $host:$tls_default" ;;
            ws) port=$http_default; note="Requires app WebSocket upgrade at /ovpn" ;;
            wss) port=$tls_default; note="Requires app TLS and WebSocket upgrade at /ovpn" ;;
        esac
        for kind in desktop mobile; do
            dest="$out/mobile/$mode.ovpn"
            remote="$host $port"
            hint="$note"
            if [[ $kind == desktop ]]; then
                dest="$out/$mode.ovpn"
                if [[ $mode != tcp && $mode != udp ]]; then
                    remote="127.0.0.1 11194"
                    hint="Run client.py $mode $host on this device"
                fi
            fi
            file=$(mktemp "$out/.profile.XXXXXXXX")
            {
                echo "# $mode - $hint"
                cat <<EOF
client
dev tun
proto $proto
remote $remote
nobind
setenv CLIENT_CERT 0
auth-user-pass
auth-nocache
remote-cert-tls server
verify-x509-name $host name
tls-version-min 1.2
cipher AES-256-GCM
auth SHA256
<ca>
EOF
                openssl x509 -in ca.crt -outform PEM
                echo '</ca>'
                if [[ $remote == "127.0.0.1 11194" ]]; then
                    echo "route $host 255.255.255.255 net_gateway"
                fi
            } >"$file"
            mv -fT "$file" "$dest"
        done
    done
    install -d -m 755 /var/lib/nf31-public
    for mode in tcp udp tls ws wss; do
        install -m 644 "$out/mobile/$mode.ovpn" "/var/lib/nf31-public/$mode.ovpn"
    done
    echo "Mobile profiles: $out/mobile (TLS, WS and WSS require client-side wrapping)"
)
if [[ ${1:-} == --profiles-only ]]; then
    generate_profiles
    exit 0
fi
tmp=$(mktemp -d /root/nf3.XXXXXXXX)
echo "Installer files and backups: $tmp"
url=https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/${NF_REF:-v3.2-ports}
for f in nf443.py ovpn/ports.py ovpn/check31.py ovpn/bridge.py ovpn/routes.py menu/m-sshovpn.sh ssh/usernew.sh ssh/trial.sh; do
    curl -fsSL --retry 2 "$url/$f" -o "$tmp/$(basename "$f")"
done
for file in m-sshovpn.sh usernew.sh trial.sh; do
    bash -n "$tmp/$file"
done
dir=/etc/openvpn/nf3
if [[ ${1:-} == --ports-only ]]; then
    [[ -s /etc/nginx/networkfree-ssh.inc && -f /var/backups/networkfree443/current.json ]]
    grep -qF '# NF31 flexible GET' /etc/nginx/networkfree-443.routes
    if ! grep -q '"shared_ports"' /var/backups/networkfree443/current.json; then
        grep -qF '# NF HTTP 8880' /etc/nginx/conf.d/xray.conf
    fi
elif [[ ${1:-} == --upgrade ]]; then
    tcp=/etc/openvpn/server/nf-tcp.conf
    bridge=/usr/local/bin/nf-vpn-bridge.py
    [[ -f $dir/managed && -f $tcp && -f $bridge ]]
    python3 -I /root/nf443-shared.py route status
    for service in nf-ovpn openvpn-server@nf-tcp nginx networkfree443; do
        systemctl is-active --quiet "$service"
    done
    cp -a "$tcp" "$tmp/tcp.before"
    cp -a "$bridge" "$tmp/bridge.before"
    generate_profiles
    rollback31() {
        trap - ERR
        echo "Restoring TCP and bridge files from $tmp" >&2
        cp -a "$tmp/tcp.before" "$tcp"
        cp -a "$tmp/bridge.before" "$bridge"
        systemctl restart openvpn-server@nf-tcp nf-ovpn
        exit 1
    }
    trap rollback31 ERR
    if ! grep -Eq '^[[:space:]]*tcp-nodelay([[:space:]]|$)' "$tcp"; then
        printf '\ntcp-nodelay\n' >> "$tcp"
        systemctl restart openvpn-server@nf-tcp
    fi
    install -m 644 "$tmp/bridge.py" "$bridge"
    systemctl restart nf-ovpn
    sleep 2
    for service in nf-ovpn openvpn-server@nf-tcp; do
        systemctl is-active "$service"
    done
    python3 -I "$tmp/routes.py"
    trap - ERR
else
if [[ ! -f $dir/managed ]]; then
    for p in /etc/openvpn/server/nf-{tcp,udp}.conf "$dir"; do
        [[ ! -e $p ]] || exit 1
    done
    [[ -z $(ss -Hlnut 'sport = :1194 or sport = :2200 or sport = :701 or sport = :702') ]] || { echo "Port conflict"; exit 1; }
    python3 - <<'PY'
import ipaddress, subprocess
for row in subprocess.check_output(['ip','-4','route'],text=True).splitlines():
    try:
        net=ipaddress.ip_network(row.split()[0],strict=False)
    except ValueError:
        continue
    if net.prefixlen and any(net.overlaps(ipaddress.ip_network(n)) for n in ['10.20.0.0/22','10.30.0.0/22']):
        raise SystemExit('VPN network overlaps '+row)
PY
fi
apt-get update
apt-get install --no-remove -y openvpn python3-websockets haproxy libnginx-mod-stream iptables openssl
if [[ ! -f /var/backups/networkfree443/current.json ]]; then
    python3 -I "$tmp/nf443.py" apply
fi
install -d -m 700 "$dir" /root/nf-profiles
touch "$dir/managed"
cd "$dir"
verify_server() {
    openssl verify -CAfile ca.crt -purpose sslserver -verify_hostname "$host" server.crt
}
if [[ ! -s server.crt ]] || ! verify_server; then
    if [[ -e /etc/openvpn/server/nf-tcp.conf || -e /etc/openvpn/server/nf-udp.conf ]]; then
        echo "Existing deployment: refusing automatic CA replacement." >&2
        exit 1
    fi
    cp -a "$dir" "$tmp/pki-before"
    (
    umask 077
    work=$(mktemp -d "$dir/issue.XXXXXXXX")
    cd "$work"
    cat >openssl.cnf <<EOF
[req]
distinguished_name = dn
prompt = no
[dn]
CN = NF3-CA
[ca_ext]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[server_ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:$host
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
    for key in ca.key server.key; do
        if [[ ! -s $dir/$key ]]; then
            openssl genrsa -out "$key" 3072
            install -m 600 "$key" "$dir/$key"
        fi
    done
    openssl req -config openssl.cnf -new -x509 -sha256 -days 3650 -extensions ca_ext -key "$dir/ca.key" -out ca.crt
    openssl req -config openssl.cnf -new -sha256 -key "$dir/server.key" -subj "/CN=$host" -out server.csr
    openssl x509 -req -sha256 -days 825 -in server.csr -CA ca.crt -CAkey "$dir/ca.key" -CAcreateserial -extfile openssl.cnf -extensions server_ext -out server.crt
    openssl verify -check_ss_sig -CAfile ca.crt ca.crt
    verify_server
    for file in ca.crt server.csr server.crt; do mv "$file" "$dir/$file"; done
    )
fi
verify_server
getent group nf-ovpn >/dev/null || groupadd --system nf-ovpn
cat >/etc/pam.d/nf-ovpn <<'EOF'
auth requisite pam_succeed_if.so uid >= 1000
auth requisite pam_succeed_if.so user ingroup nf-ovpn
auth required pam_unix.so
account required pam_unix.so
EOF
for mode in tcp udp; do
    port=1194; network=10.20.0.0; proto=tcp-server
    if [[ $mode == udp ]]; then port=2200; network=10.30.0.0; proto=udp; fi
    cat >"/etc/openvpn/server/nf-$mode.conf" <<EOF
port $port
proto $proto
$(if [[ $mode == tcp ]]; then echo tcp-nodelay; fi)
dev nf-$mode
dev-type tun
topology subnet
server $network 255.255.252.0
ca $dir/ca.crt
cert $dir/server.crt
key $dir/server.key
dh none
tls-version-min 1.2
cipher AES-256-GCM
auth SHA256
verify-client-cert none
username-as-common-name
plugin /usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so nf-ovpn
push "redirect-gateway def1"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 60
persist-key
persist-tun
verb 3
EOF
done
generate_profiles
cat >/usr/local/sbin/nf-vpn-net <<'NET'
#!/bin/bash
set -Eeu -o pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo "Network setup failed at line $LINENO: $BASH_COMMAND" >&2' ERR
wan=$(ip -4 route get 1.1.1.1 | awk 'NR==1 {for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}')
[[ -n $wan ]] || { echo "No IPv4 egress interface"; exit 1; }
echo "VPN egress: $wan"
sysctl -w net.ipv4.ip_forward=1
rule() {
    local table=$1 chain=$2
    shift 2
    iptables -w -t "$table" -C "$chain" "$@" 2>/dev/null || iptables -w -t "$table" -I "$chain" 1 "$@"
}
for mode in tcp udp; do
    net=10.20.0.0/22
    if [[ $mode == udp ]]; then net=10.30.0.0/22; fi
    rule nat POSTROUTING -s "$net" -o "$wan" -j MASQUERADE
    rule filter FORWARD -i "nf-$mode" -o "$wan" -s "$net" -j ACCEPT
    rule filter FORWARD -o "nf-$mode" -i "$wan" -d "$net" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
done
NET
chmod 755 /usr/local/sbin/nf-vpn-net
install -m 644 "$tmp/bridge.py" /usr/local/bin/nf-vpn-bridge.py
cat >/etc/systemd/system/nf-ovpn-net.service <<'UNIT'
[Unit]
Description=NETWORKFREE OpenVPN IPv4 forwarding and NAT
Wants=network-online.target
After=network-online.target netfilter-persistent.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nf-vpn-net
RemainAfterExit=yes
UNIT
cat >/etc/systemd/system/nf-ovpn.service <<'UNIT'
[Unit]
Requires=nf-ovpn-net.service
After=nf-ovpn-net.service network-online.target openvpn-server@nf-tcp.service openvpn-server@nf-udp.service
Wants=network-online.target openvpn-server@nf-tcp.service openvpn-server@nf-udp.service
[Service]
# Keep the bridge identity separate from the permanent nf-ovpn PAM group.
DynamicUser=yes
User=nf-ovpn-ws
# Loopback TCP 701 and 702 are privileged on Ubuntu Focal.
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ExecStart=/usr/bin/python3 -I /usr/local/bin/nf-vpn-bridge.py
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
diagnose() {
    journalctl -b -u "$1" -n 35 --no-pager || true
    exit 1
}
systemctl restart nf-ovpn-net || diagnose nf-ovpn-net
for s in openvpn-server@nf-tcp openvpn-server@nf-udp nf-ovpn; do
    systemctl enable "$s"
    systemctl restart "$s" || diagnose "$s"
done
sleep 2
for s in openvpn-server@nf-tcp openvpn-server@nf-udp nf-ovpn; do systemctl is-active "$s" || diagnose "$s"; done
python3 -I "$tmp/routes.py"
fi
for item in ports.py:/usr/local/sbin/nf-ports.py check31.py:/root/check31.py nf443.py:/root/nf443-shared.py m-sshovpn.sh:/usr/bin/m-sshovpn usernew.sh:/usr/bin/usernew trial.sh:/usr/bin/trial; do
    dst=${item#*:}
    if [[ -e $dst ]]; then cp -a "$dst" "$tmp/$(basename "$dst").bak"; fi
    install -m 755 "$tmp/${item%:*}" "$dst"
done
cat >/etc/systemd/system/nf-public-ports.service <<'PORTUNIT'
[Unit]
Description=NETWORKFREE OpenVPN public IPv4 ports
After=network-online.target netfilter-persistent.service nf-ovpn-net.service
Wants=network-online.target
Before=openvpn-server@nf-tcp.service openvpn-server@nf-udp.service
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 -I /usr/local/sbin/nf-ports.py --restore
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
PORTUNIT
systemctl daemon-reload
systemctl enable --now nf-public-ports.service
if [[ ${1:-} == --ports-only ]]; then
    echo "Shared port manager installed. SSH menu 16. Backups in $tmp"
    exit 0
fi
python3 -I /root/nf443-shared.py ports
echo "OpenVPN profiles in /root/nf-profiles. Use SSH menu 15 to authorize existing users."
