#!/bin/bash
MYIP=$(wget -qO- ipv4.icanhazip.com);
echo "Checking VPS"
clear
# CARI APA
echo -e "\e[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "\E[0;100;33m       • NF SSH MENU •         \E[0m"
echo -e "\e[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e ""
echo -e " [\e[36m•1\e[0m] Create SSH & WS Account"
echo -e " [\e[36m•2\e[0m] Trial SSH & WS Account"
echo -e " [\e[36m•3\e[0m] Renew SSH & WS Account"
echo -e " [\e[36m•4\e[0m] Delete SSH & WS Account"
echo -e " [\e[36m•5\e[0m] Check User Login SSH & WS"
echo -e " [\e[36m•6\e[0m] List Member SSH & WS"
echo -e " [\e[36m•7\e[0m] Delete User Expired SSH & WS"
echo -e " [\e[36m•8\e[0m]  Set up Autokill SSH"
echo -e " [\e[36m•9\e[0m]  Check Users Who Do Multi Login Multi"
echo -e " [\e[36m•10\e[0m] User list created Account"
echo -e " [\e[36m•11\e[0m] Change Banner SSH"
echo -e " [\e[36m•12\e[0m] Set Lock User"
echo -e " [\e[36m•13\e[0m] Set Unlock User"
echo -e " [\e[36m•14\e[0m] SSH Routing Manager"
echo -e " [\e[36m•15\e[0m] OpenVPN Accounts & Profiles"
echo -e " [\e[36m•16\e[0m] Shared Ports (SSH / OpenVPN / Xray)"
if [[ -x /usr/local/sbin/nf-hy-menu ]]; then
echo -e " [\e[36m•17\e[0m] UDP Hysteria"
fi
if [[ -x /usr/local/sbin/nf-slowdns ]]; then
echo -e " [\e[36m•18\e[0m] SlowDNS UDP 53"
fi
echo -e " [\e[31m•0\e[0m] Back to NF Menu"
echo ""
echo -e "\e[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e ""
read -p " Select menu :  "  opt
echo -e ""
case $opt in
18) /usr/local/sbin/nf-slowdns; exec bash /usr/bin/m-sshovpn ;;
17) /usr/local/sbin/nf-hy-menu; exec bash /usr/bin/m-sshovpn ;;
1) clear ; usernew ; exit ;;
2) clear ; trial ; exit ;;
3) clear ; renew ; exit ;;
4) clear ; hapus ; exit ;;
5) clear ; cek ; exit ;;
6) clear ; member ; exit ;;
7) clear ; delete ; exit ;;
8) clear ; autokill ; exit ;;
9) clear ; ceklim ; exit ;;
10) clear ; cat /etc/log-create-ssh.log ; exit ;;
11) clear ; nano /etc/issue.net ; exit ;;
12) clear ; user-lock ; exit ;;
13) clear ; user-unlock ; exit ;;
14)
    clear
    if ! grep -qF 'include /etc/nginx/networkfree-ssh.inc;' /etc/nginx/networkfree-443.routes; then
        python3 -I /root/nf443-shared.py route
    else
        python3 -I - 3<&0 <<'PYSSH'
import os, re, sys, subprocess, tempfile, fcntl, socket
from pathlib import Path
tty = os.fdopen(3)
policy = Path('/etc/nginx/networkfree-ssh.inc')
tls = ['python3', '-I', '/root/nf443-shared.py', 'route']
names = {'22':'OpenSSH', '69':'Dropbear'}
def ask(prompt):
    print(prompt, end='', flush=True)
    line = tty.readline()
    return line.strip() if line else '0'
def save(data):
    with tempfile.NamedTemporaryFile(dir=policy.parent, mode='w', delete=False) as f:
        f.write(data)
    os.replace(f.name, policy)
def apply(choice, port):
    with open('/run/nf-ssh-policy.lock','a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        original = policy.read_text()
        ws, wss = read(original)
        if choice in ('1','2','4','5'):
            with socket.create_connection(('127.0.0.1',int(port)),3):
                pass
            if choice != '2':
                ws = port
            if choice != '1':
                wss = port
            data = 'set $nf_ssh_port %s;\nif ($scheme = https) { set $nf_ssh_port %s; }\n' % (ws,wss)
            save(data)
        try:
            if policy.read_text() != original:
                subprocess.run(['nginx','-t'],check=True)
                subprocess.run(['systemctl','reload','nginx'],check=True)
            if choice in ('3','4','5'):
                subprocess.run(tls + ['222' if port=='22' else '777'],check=True)
        except BaseException:
            if policy.read_text() != original:
                save(original)
                subprocess.run(['systemctl','reload','nginx'],check=True)
            raise
def read(data):
    m = re.fullmatch(r'set \$nf_ssh_port (22|69);\nif \(\$scheme = https\) \{ set \$nf_ssh_port (22|69); \}\n', data)
    if not m:
        sys.exit('Unexpected SSH policy. Review '+str(policy))
    return m.groups()
def row(n,name):
    print(' [\033[%sm•%s\033[0m] %s' % ('36' if n else '31',n,name))
while True:
    ws,wss = read(policy.read_text())
    print('\n\033[100;33m       NF SSH ROUTING MANAGER       \033[0m')
    print(' SSH WS ',subprocess.check_output(['python3','-I','/usr/local/sbin/nf-ports.py','ws'],text=True).strip(),'->',names[ws],ws)
    print(' SSH WSS ',subprocess.check_output(['python3','-I','/usr/local/sbin/nf-ports.py','tls'],text=True).strip(),'->',names[wss],wss,flush=True)
    subprocess.run(tls+['status'],check=True)
    print(' New connections only')
    for i,label in enumerate(['SSH WS (all HTTP ports)','SSH WSS (all TLS ports)','SSH SSL/TLS (all TLS ports)','All to OpenSSH','All to Dropbear'],1):
        row(i,label)
    row(0,'Back')
    choice = ask(' Select [0-5] > ')
    if choice == '0':
        break
    if choice in ('1','2','3'):
        print('\n\033[1;33m Select SSH backend\033[0m')
        row(1,'OpenSSH')
        row(2,'Dropbear')
        row(0,'Back')
        selected = ask(' Select [0-2] > ')
        if selected not in ('1','2'):
            continue
        port = '22' if selected=='1' else '69'
    elif choice in ('4','5'):
        port = '22' if choice=='4' else '69'
    else:
        continue
    try:
        apply(choice,port)
    except (OSError,subprocess.CalledProcessError) as err:
        print('Switch failed:',err)
PYSSH
    fi
    read -rp "Press Enter to return " _
    exec bash /usr/bin/m-sshovpn
    ;;
16)
    clear
    python3 -I /usr/local/sbin/nf-ports.py
    exec bash /usr/bin/m-sshovpn
    ;;
15)
    clear
    echo -e "\e[100;33m    NF OPENVPN ACCOUNTS & PROFILES    \e[0m"
    echo "Profiles in /root/nf-profiles"
    ls /root/nf-profiles
    getent group nf-ovpn
    echo -e " [\e[36m•1\e[0m] Allow existing SSH user"
    echo -e " [\e[36m•2\e[0m] Revoke VPN at next login"
    echo -e " [\e[31m•0\e[0m] Back"
    read -rp " Select [0-2] > " action
    if [[ $action == 1 || $action == 2 ]]; then
        read -rp "Username: " vpnuser
        if [[ $vpnuser =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] && [[ $(id -u "$vpnuser") -ge 1000 ]]; then
            if [[ $action == 1 ]]; then
                usermod -aG nf-ovpn "$vpnuser"
            else
                gpasswd -d "$vpnuser" nf-ovpn
            fi
        fi
        read -rp "Enter to return " _
    fi
    exec bash /usr/bin/m-sshovpn
    ;;
0) clear ; menu ; exit ;;
x) exit ;;
*) echo " EREN YEAGER " ; sleep 1 ; m-sshovpn ;;
esac


