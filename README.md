# NETWORKFREE v1.0.0 · Ubuntu 20.04 x86_64

Fresh installation only. The maintainer reported a successful manual installation on Ubuntu 20.04.6 using [this source snapshot](https://github.com/buttacuore2/NETWORKFREE/tree/6f74f6f1163695c76285ab5b7f44015211a6c289). The launcher below automates that procedure. External packages and third-party downloads remain subject to change.

## Install

Use an interactive root shell over IPv4 on a clean VPS. Keep provider console access and take a snapshot first. The legacy installer changes SSH, PAM, DNS and swap settings, removes UFW/firewalld and disables IPv6. It uses Python 2.7 and Xray 1.6.1. Ubuntu 20.04 is past standard support. Review the scripts before deployment.

Point the hostname's A record to this server. Use DNS only for issuance, remove stale AAAA records and allow inbound TCP 80 and 443.

```bash
cd /root && wget -O install-focal.sh https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/c16c30f9e42af7a4dd3d7ff2bc69641c6ca71a52/install-focal.sh && bash install-focal.sh
```

1. Type `INSTALL` to confirm. Keep the terminal connected.
2. Choose option `2` for your own domain. Enter a hostname without a scheme or port and follow Certbot's prompts.
3. Check the exit code and service status before manually rebooting. Automatic reboot is disabled in this launcher.

```bash
nginx -t
systemctl is-active ssh nginx xray stunnel4 dropbear ws-stunnel ws-dropbear certbot.timer
systemctl --failed --no-pager
```

If setup stops, inspect the private log path printed on screen with `tail -80 /root/networkfree-install.XXXXXXXX.log` using the actual filename. Redact secrets before sharing. Do not rerun a fresh install on a partially configured server.

## Cloudflare settings
<br>
- SSL/TLS : FULL<br>
- SSL/TLS Recommender : OFF<br>
- GRPC : ON<br>
- WEBSOCKET : ON<br>
- Always Use HTTPS : OFF<br>
- UNDER ATTACK MODE : OFF<br>
<br>

## Service & Port:
<br>
- OpenSSH                  : 22<br>
- OpenSSH(JIO5G NO PAYLOAD): 53<br>
- SSH Websocket            : 80<br>
- SSH SSL Websocket        : 443<br>
- Stunnel4                 : 222, 777<br>
- Dropbear                 : 109, 143<br>
- Badvpn                   : 7100-7900<br>
- Nginx                    : 81<br>
- Vmess WS TLS             : 443<br>
- Vless WS TLS             : 443<br>
- Trojan WS TLS            : 443<br>
- Shadowsocks WS TLS       : 443<br>
- Vmess WS none TLS        : 80<br>
- Vless WS none TLS        : 80<br>
- Trojan WS none TLS       : 80<br>
- Shadowsocks WS none TLS  : 80<br>
- Vmess gRPC               : 443<br>
- Vless gRPC               : 443<br>
- Trojan gRPC              : 443<br>
- Shadowsocks gRPC         : 443<br>
<br>
