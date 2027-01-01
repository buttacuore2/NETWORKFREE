#!/bin/bash

# Ensure the script is run as root
if [ "${EUID}" -ne 0 ]; then
    echo "You need to run this script as root"
    sleep 5
    exit 1
fi

# Check virtualization
if [ "$(systemd-detect-virt)" == "openvz" ]; then
    echo "OpenVZ is not supported"
    sleep 5
    exit 1
fi

umask 022
if [[ "$1" != --resume-config ]]; then
for existing in /etc/xray/config.json /etc/xray/xray.crt /etc/xray/xray.key /etc/nginx/conf.d/xray.conf; do
    if [[ -e $existing || -L $existing ]]; then
        echo "Fresh installs only. Existing $existing detected, stopping to protect accounts and TLS." >&2
        exit 1
    fi
done
fi

resume=0
if [[ "$1" == "--resume-xray" || "$1" == "--resume-config" ]]; then
    resume=1
    if [[ "$1" == "--resume-config" ]]; then
        resume=2
        [[ -s /etc/xray/config.json && ! -e /root/log-install.txt ]] || {
            echo "Expected partial installation before the final service summary."
            exit 1
        }
    fi
    [[ -s /etc/xray/domain && -s /etc/nginx/conf.d/vps.conf && -s /etc/stunnel/stunnel.conf ]] || {
        echo "Incomplete SSH stage or missing domain. Cannot resume." >&2
        exit 1
    }
    systemctl is-active --quiet stunnel4 || exit 1
    cd "$(mktemp -d /root/networkfree-resume.XXXXXXXX)" || exit 1
    echo "Resuming Xray for $(cat /etc/xray/domain). No automatic reboot."
else
# Create necessary directories and files
mkdir -p /etc/xray /etc/v2ray
touch /etc/xray/domain /etc/v2ray/domain /etc/xray/scdomain /etc/v2ray/scdomain

# Update and install required packages
apt-get update
apt-get install -y software-properties-common build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev libsqlite3-dev wget curl llvm libncurses5-dev libncursesw5-dev xz-utils tk-dev libffi-dev liblzma-dev git dos2unix

# Download and install Python 2.7 from source
cd /usr/src
wget https://www.python.org/ftp/python/2.7.18/Python-2.7.18.tgz
tar xzf Python-2.7.18.tgz
cd Python-2.7.18
./configure --enable-optimizations
make altinstall

# Ensure python2.7 is the command for Python 2.7
update-alternatives --install /usr/bin/python python /usr/local/bin/python2.7 1
update-alternatives --set python /usr/local/bin/python2.7

# Check that 'python' command works and points to Python 2.7
if ! python --version 2>&1 | grep -q "Python 2.7"; then
    echo "Failed to set python to Python 2.7"
    exit 1
fi

# Domain configuration
echo "1. Use Our NF Domain Random"
echo "2. Choose Your Own Domain"
read -rp "Input 1 or 2: " dns
if [ "$dns" -eq 1 ]; then
    # Download cf script and convert line endings
    wget https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/refs/heads/v3-openvpn/ssh/cf
    dos2unix cf
    bash cf
elif [ "$dns" -eq 2 ]; then
    read -rp "Enter Your Domain: " dom
    printf 'IP=%s\n' "$dom" > /var/lib/ipvps.conf
    echo "$dom" > /root/scdomain
    echo "$dom" > /etc/xray/scdomain
    echo "$dom" > /etc/xray/domain
    echo "$dom" > /etc/v2ray/domain
    echo "$dom" > /root/domain
else
    echo "Not Found Argument"
    exit 1
fi

fi

# Fetch each installer into a fresh file, never execute a stale wget copy.
run_stage() (
    set -eo pipefail
    ref=refs/heads/v3-openvpn
    if [[ "$1" == dropbear.sh ]]; then
        ref=1e6d0e4eb6797deea5301c8cc35e152a40c92ca7
    fi
    if (( resume )) && [[ "$1" == xray/ins-xray.sh ]]; then
        ref=9296413ac1a9efaefd29d29a2132ebdb2263b5da
    fi
    stage=$(mktemp)
    trap 'rm -f "$stage"' EXIT
    curl -fsSL --retry 2 --max-time 120 -o "$stage" "https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/$ref/$1"
    test -s "$stage"
    sed -i 's/\r$//' "$stage"
    bash -n "$stage"
    if (( resume == 2 )) && [[ "$1" == xray/ins-xray.sh ]]; then
        bash "$stage" --resume-config
    else
        bash "$stage"
    fi
)
for part in ssh/ssh-vpn.sh xray/ins-xray.sh sshws/insshws.sh; do
    if (( resume )) && [[ "$part" == ssh/ssh-vpn.sh ]]; then continue; fi
    echo "Starting $part"
    run_stage "$part"
    result=$?
    if (( result != 0 )); then
        echo "Installation failed in $part. Automatic reboot cancelled." >&2
        exit "$result"
    fi
done

# Setup environment for auto-reboot
ln -fs /usr/share/zoneinfo/Africa/Casablanca /etc/localtime
sysctl -w net.ipv6.conf.all.disable_ipv6=1
sysctl -w net.ipv6.conf.default.disable_ipv6=1

# Log setup
mkdir -p /var/lib/

run_stage dropbear.sh
if (( $? != 0 )); then
    echo "Dropbear setup failed. Reboot cancelled."
    exit 1
fi

verify_install() {
    local service port
    for service in nginx xray stunnel4 ws-stunnel dropbear; do
        systemctl is-active --quiet "$service" || { echo "$service is not active"; return 1; }
    done
    local pid rows
    pid=$(systemctl show dropbear.service -p MainPID --value) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    for port in 69 109 143; do
        rows=$(ss -Hlnpt "sport = :$port") || return 1
        if [[ -z $rows ]] || grep -vF "\"dropbear\",pid=$pid," <<< "$rows"; then
            echo "Expected Dropbear PID $pid on TCP $port"; return 1
        fi
        if [[ $port == 69 ]] && grep -vF '127.0.0.1:69 ' <<< "$rows"; then
            echo "TCP 69 must be loopback-only"; return 1
        fi
    done
    for port in 80 443 222 777 700; do
        [[ -n $(ss -Hlnpt "sport = :$port") ]] || { echo "Missing TCP listener $port"; return 1; }
    done
}
verify_install || exit 1

# Installation summary
echo "===================================="
echo " _   _   _____     ______  _   _ "
echo "| \ | | |  _\ \   / /  _ \| \ | |"
echo "|  \| | | |_ \ \ / /| |_) |  \| |"
echo "| |\  | |  _| \ V / |  __/| |\  |"
echo "|_| \_| |_|    \_/  |_|   |_| \_|"
echo "===================================="        
echo "Services and Ports:"
echo " - OpenSSH: 22"
echo " - SSH Websocket: 80"
echo " - SSH SSL Websocket: 443"
echo " - Stunnel4: 222, 777"
echo " - Dropbear: 109, 143"
echo " - Badvpn: 7100-7900"
echo " - Nginx: 81"
echo " - Vmess WS TLS: 443"
echo " - Vless WS TLS: 443"
echo " - Trojan WS TLS: 443"
echo " - Shadowsocks WS TLS: 443"
echo " - Vmess WS none TLS: 80"
echo " - Vless WS none TLS: 80"
echo " - Trojan WS none TLS: 80"
echo " - Shadowsocks WS none TLS: 80"
echo " - Vmess gRPC: 443"
echo " - Vless gRPC: 443"
echo " - Trojan gRPC: 443"
echo " - Shadowsocks gRPC: 443"
echo "=================================================================="
echo "Contact: t.me/buttacuore"
echo "=================================================================="

# Additional commands
bash <(curl -Ls https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/refs/heads/v3-openvpn/dnsdisable.sh)
wget -O /root/log-install.txt https://github.com/buttacuore2/NETWORKFREE/raw/refs/heads/v3-openvpn/log-install.txt
bash <(curl -Ls https://github.com/buttacuore2/NETWORKFREE/raw/refs/heads/v3-openvpn/swap.sh)
verify_install || exit 1
stage3=$(mktemp /root/nf-v3.XXXXXXXX) || exit 1
curl -fsSL --retry 2 https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/v3-openvpn/ovpn/install.sh -o "$stage3" || exit 1
bash "$stage3" || { echo "V3 failed. Resume with bash $stage3"; exit 1; }
if (( resume )); then
    echo "Resume finished. Check services before rebooting manually."
    exit 0
fi
echo "V3 installation finished. Check services before a manual reboot."
