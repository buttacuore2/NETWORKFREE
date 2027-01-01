# NETWORKFREE v2 · Experimental shared TCP 443

This branch adds a migration for a running v1 host. The v1 installer below still installs v1. Keep an OpenSSH management session on port 22, console access and a VM snapshot. Do not run an earlier SNI-based migration at the same time.

## How traffic is handled

Nginx stream accepts TCP 443 and forwards to a dedicated HAProxy process on loopback with the peer address. HAProxy presents the existing web certificate and inspects the first decrypted bytes. SSH identification or a silent client after a three-second inspection window goes through a separate TLS connection to the existing Stunnel service on 127.0.0.1:222. HTTP/2 and HTTP/1.1 data go back over TLS to local Nginx on 18443 with the corresponding ALPN and PROXY header. The web routes and TCP 80 stay in use. No SNI match is required.

Use SSH over TLS, port 443, no WebSocket or HTTP payload. Use the existing web DNS name for certificate validation, even when the client omits SNI. Direct origin connectivity is required for SSH. A normal Cloudflare HTTP proxy cannot forward this raw SSH stream. The public certificate differs from the old Stunnel certificate. Pinned clients must account for that. Stunnel certificate replacement requires updating the router trust anchor. A Certbot hook reloads the router when the web certificate renews.

## Existing active v2 migrations

Download the current helper below and run `python3 -I /root/nf443-shared.py ports` instead of applying again. This updates only the SSH and trial account port display and stores rollback metadata. Use the updated helper for rollback. New migrations add 443 automatically. Direct Stunnel ports 222 and 777 remain enabled, subject to firewall and NAT policy.

## SSH TLS destination on an active v2 server

The administrator can select the destination of all new SSH/TLS sessions on 443. The SSH username is unavailable when this routing decision is made. Direct ports, HTTP, WebSocket and gRPC routing are unchanged. Changing SSH servers can change the SSH host key. Verify the new fingerprint through a trusted channel.

Install the management files once as root on a standard installation:

```bash
(
set -e
d=$(mktemp -d /root/nf-route.XXXXXXXX)
base=https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/9cd6945efa49a4bfd96f6757d7097eed59da944b
curl -fsSL "$base/nf443.py" -o "$d/tool"
curl -fsSL "$base/menu/m-sshovpn.sh" -o "$d/menu"
cp -a /root/nf443-shared.py /usr/bin/m-sshovpn "$d/"
install -m 0700 "$d/tool" /root/nf443-shared.py
install -m 0755 "$d/menu" /usr/bin/m-sshovpn
echo "Backup: $d"
)
```

Use option 14 in the SSH menu or run `python3 -I /root/nf443-shared.py route`. Choose 1 for Stunnel 222 to OpenSSH or 2 for Stunnel 777 to Dropbear. The command accepts an explicit destination or status after route. It validates the new backend and attempts to revert if probes fail.

## Operator steps on Ubuntu 20.04

```bash
cd /root
curl -fsSLo nf443-shared.py https://raw.githubusercontent.com/buttacuore2/NETWORKFREE/9cd6945efa49a4bfd96f6757d7097eed59da944b/nf443.py
apt-get update && apt-get install --no-remove haproxy libnginx-mod-stream
python3 -I nf443-shared.py check
```

Review package changes. Only proceed if the baseline passes. The dedicated service is networkfree443.service. It does not overwrite the system haproxy.cfg. No DNS modifications or new certificate requests are made.

```bash
python3 -I /root/nf443-shared.py apply
python3 -I /root/nf443-shared.py test
```

Apply checks the old routes first and runs a preview on 127.0.0.1:14443 before changing the public listener. Local probes check WS handshakes, gRPC responses, and SSH greetings with no SNI, both client-first and server-first. Test authenticated sessions remotely as well. This integration has not been tested on the target host. Very slow HTTP clients sending no data for three seconds may be treated as SSH. HTTPS logs for proxied domains may show the proxy IP.

On failure the tool attempts to restore the saved configuration. Backups are in /var/backups/networkfree443. To revert manually:

```bash
python3 -I /root/nf443-shared.py rollback
```

The original 222 port stays available. Rollback retains installed packages and refuses to discard manual changes to managed files.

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
