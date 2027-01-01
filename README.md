# NETWORKFREE v2 · Shared TCP 443 (experimental)

Upgrade an existing working v1 installation. The v1 installer below still provisions port 222. The separate migration moves the OpenSSH TLS listener from 222 to 443. The SSH protocol and credentials stay the same.

1. Point a dedicated DNS-only A record to the server. Keep the current web hostname for WebSocket and gRPC. Ensure TCP 80 and 443 reach the origin.
2. Keep an OpenSSH session on port 22. Use a snapshot. A Stunnel restart can disconnect existing TLS sessions.
3. Run as root on Ubuntu 20.04. Replace the example SSH hostname.

```bash
cd /root
curl -fsSLo nf443.py https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/aa1276df08b95ab6f8fb4a83804ca6e347d18e50/nf443.py
python3 -I nf443.py check ssh.example.org
```

If the stream module is missing, install the matching Ubuntu libnginx-mod-stream package and repeat the check. After a successful check and DNS setup:

```bash
python3 -I nf443.py apply ssh.example.org --issue && python3 -I nf443.py test
```

Set the client to SSH over TLS, port 443, using the dedicated name as host and SNI. Keep certificate verification enabled. No WebSocket or HTTP payload. Clients without matching SNI reach the original web service. Port 777 stays unchanged.

Backups are under /var/backups/networkfree443. To restore port 222 use `python3 -I /root/nf443.py rollback`. This does not revoke certificates or change DNS. Local probes do not confirm external authentication. Verify with a real client. The v2 integration has not been tested on the target VPS.

---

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
