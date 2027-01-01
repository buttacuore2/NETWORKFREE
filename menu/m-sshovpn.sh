#!/bin/bash
MYIP=$(wget -qO- ipv4.icanhazip.com);
echo "Checking VPS"
clear
# CARI APA
echo -e "\e[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "\E[0;100;33m       • NF SSH MENU •         \E[0m"
echo -e "\e[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e ""
echo -e " [\e[36m•1\e[0m] Create SSH & WS Account        [\e[36m•8\e[0m]  Set up Autokill SSH "
echo -e " [\e[36m•2\e[0m] Trial SSH & WS Account         [\e[36m•9\e[0m]  Check Users Who Do Multi Login Multi"
echo -e " [\e[36m•3\e[0m] Renew SSH & WS Account         [\e[36m•10\e[0m] User list created Account "
echo -e " [\e[36m•4\e[0m] Delete SSH & WS Account        [\e[36m•11\e[0m] Change Banner SSH"
echo -e " [\e[36m•5\e[0m] Check User Login SSH & WS      [\e[36m•12\e[0m] Set Lock User "
echo -e " [\e[36m•6\e[0m] List Member SSH & WS           [\e[36m•13\e[0m] Set Unlock User "
echo -e " [\e[36m•7\e[0m] Delete User Expired SSH & WS   [\e[36m•14\e[0m] SSH SSL/TLS 443 Routing"
echo -e " [\e[36m•15\e[0m] OpenVPN Accounts & Profiles"
echo -e " [\e[31m•0\e[0m] Back to NF Menu"
echo ""
echo -e "\e[33m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e ""
read -p " Select menu :  "  opt
echo -e ""
case $opt in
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
    python3 -I /root/nf443-shared.py route
    read -rp "Press Enter to return " _
    exec bash /usr/bin/m-sshovpn
    ;;
15)
    echo "Profiles in /root/nf-profiles"
    ls /root/nf-profiles
    getent group nf-ovpn
    read -rp "1) Allow existing SSH user  2) Revoke VPN at next login  Enter) Back " action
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
