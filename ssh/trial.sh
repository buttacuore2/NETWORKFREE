#!/bin/bash
MYIP=$(wget -qO- ipv4.icanhazip.com);
echo "Checking VPS"
clear
cekray=`cat /root/log-install.txt | grep -ow "XRAY" | sort | uniq`
if [ "$cekray" = "XRAY" ]; then
domen=`cat /etc/xray/domain`
else
domen=`cat /etc/v2ray/domain`
fi
portsshws="80, 8080, 8880"
wsssl=`cat /root/log-install.txt | grep -w "SSH SSL Websocket" | cut -d: -f2 | awk '{print $1}'`

clear
IP=$(curl -sS ifconfig.me);
ossl=`cat /root/log-install.txt | grep -w "OpenVPN" | cut -f2 -d: | awk '{print $6}'`
opensh=`cat /root/log-install.txt | grep -w "OpenSSH" | cut -f2 -d: | awk '{print $1}'`
db=`cat /root/log-install.txt | grep -w "Dropbear" | cut -f2 -d: | awk '{print $1,$2}'`
ssl="$(cat ~/log-install.txt | grep -w "Stunnel4" | cut -d: -f2)"
nfurl=""
nftcp=1194
nfudp=2200
if [[ -f /usr/local/sbin/nf-ports.py ]]; then
    nftcp=$(python3 -I /usr/local/sbin/nf-ports.py tcp) || exit 1
    nfudp=$(python3 -I /usr/local/sbin/nf-ports.py udp) || exit 1
    portsshws=$(python3 -I /usr/local/sbin/nf-ports.py ws) || exit 1
    wsssl=$(python3 -I /usr/local/sbin/nf-ports.py tls) || exit 1
    ssl=" $wsssl, 222, 777"
    nfurl=":${wsssl%% *}"
    if [[ $nfurl == :443 ]]; then nfurl=""; fi
fi
sqd="$(cat ~/log-install.txt | grep -w "Squid" | cut -d: -f2)"
ovpn="$(netstat -nlpt | grep -i openvpn | grep -i 0.0.0.0 | awk '{print $4}' | cut -d: -f2)"
ovpn2="$(netstat -nlpu | grep -i openvpn | grep -i 0.0.0.0 | awk '{print $4}' | cut -d: -f2)"

OhpSSH=`cat /root/log-install.txt | grep -w "OHP SSH" | cut -d: -f2 | awk '{print $1}'`
OhpDB=`cat /root/log-install.txt | grep -w "OHP DBear" | cut -d: -f2 | awk '{print $1}'`
OhpOVPN=`cat /root/log-install.txt | grep -w "OHP OpenVPN" | cut -d: -f2 | awk '{print $1}'`

Login=trial`</dev/urandom tr -dc X-Z0-9 | head -c4`
hari="1"
Pass=$(openssl rand -hex 10) || exit 1
echo Ping Host
echo Create Akun: $Login
sleep 0.5

sleep 0.5
clear
useradd -e `date -d "$masaaktif days" +"%Y-%m-%d"` -s /bin/false -G nf-ovpn -M -- "$Login" || exit 1
exp="$(chage -l $Login | grep "Account expires" | awk -F": " '{print $2}')"
printf '%s:%s\n' "$Login" "$Pass" | chpasswd || exit 1
if [[ -f /etc/nf-hysteria/auth-key ]] && getent group nf-hy >/dev/null; then
    usermod -aG nf-hy -- "$Login" || exit 1
fi
PID=`ps -ef |grep -v grep | grep sshws |awk '{print $2}'`

if [[ ! -z "${PID}" ]]; then
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "\E[0;41;36m            NT TRIAL SSH              \E[0m"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "Username   : $Login"
printf 'Password    : %s\n' "$Pass"
if [[ -f /etc/nf-hysteria/auth-key ]] && id -nG "$Login" | tr ' ' '\n' | grep -qx nf-hy; then
    printf 'HY Auth     : %s:%s\n' "$Login" "$Pass"
fi
echo -e "Expired On : $exp"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "IP         : $IP"
echo -e "Host       : $domen"
echo -e "OpenSSH    : $opensh"
echo -e "Dropbear   : $db"
echo -e "SSH WS     : $portsshws"
echo -e "SSH SSL WS : $wsssl"
echo -e "SSL/TLS    :$ssl"
echo -e "UDPGW      : 7100-7900"
printf '\033[1;33mOpenVPN\033[0m\n TCP        : %s\n UDP        : %s\n TLS        : %s\n' "$nftcp" "$nfudp" "$wsssl"
echo "WS paths    : / (legacy auto) | /ssh | /ovpn"
echo -e "\e[1;33mOpenVPN downloads\e[0m (TLS/WS/WSS need app wrapping)"
for nfmode in tcp udp tls ws wss; do
    echo "https://$(cat /etc/xray/domain)$nfurl/$nfmode.ovpn"
done
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "Payload WSS"
echo -e "GET wss://isi_bug_disini HTTP/1.1[crlf]Host: ${domen}[crlf]Upgrade: websocket[crlf][crlf]"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "Payload WS"
echo -e "GET / HTTP/1.1[crlf]Host: $domen[crlf]Upgrade: websocket[crlf][crlf]"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

else

echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "\E[0;41;36m            NT TRIAL SSH              \E[0m"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "Username   : $Login"
printf 'Password    : %s\n' "$Pass"
if [[ -f /etc/nf-hysteria/auth-key ]] && id -nG "$Login" | tr ' ' '\n' | grep -qx nf-hy; then
    printf 'HY Auth     : %s:%s\n' "$Login" "$Pass"
fi
echo -e "Expired On : $exp"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "IP         : $IP"
echo -e "Host       : $domen"
echo -e "OpenSSH    : $opensh"
echo -e "Dropbear   : $db"
echo -e "SSH WS     : $portsshws"
echo -e "SSH SSL WS : $wsssl"
echo -e "SSL/TLS    :$ssl"
echo -e "UDPGW      : 7100-7900"
printf '\033[1;33mOpenVPN\033[0m\n TCP        : %s\n UDP        : %s\n TLS        : %s\n' "$nftcp" "$nfudp" "$wsssl"
echo "WS paths    : / (legacy auto) | /ssh | /ovpn"
echo -e "\e[1;33mOpenVPN downloads\e[0m (TLS/WS/WSS need app wrapping)"
for nfmode in tcp udp tls ws wss; do
    echo "https://$(cat /etc/xray/domain)$nfurl/$nfmode.ovpn"
done
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "Payload WSS"
echo -e "GET wss://isi_bug_disini HTTP/1.1[crlf]Host: ${domen}[crlf]Upgrade: websocket[crlf][crlf]"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "Payload WS"
echo -e "GET / HTTP/1.1[crlf]Host: $domen[crlf]Upgrade: websocket[crlf][crlf]"
echo -e "\033[0;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
fi
echo ""
read -n 1 -s -r -p "Press any key to back on menu"
m-sshovpn

