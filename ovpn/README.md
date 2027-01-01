# NETWORKFREE V3 — Ubuntu 20.04 amd64

Experimental integration. Take a VM snapshot first. Keep an SSH session on 22 open.
For a working V2 system run only bash ovpn/install.sh as root. For a fresh VM run
bash setup1.sh from v3-openvpn. Both fetch components from the live branch.
The installer enables IPv4 forwarding, sets up NAT and forwarding for the VPN
subnets and reloads the shared router. It does not open your provider firewall.
Allow TCP 1194, UDP 2200 and TCP 80/443 as needed. Use DNS-only records pointing
directly to the server. Do not expose 701 or 702.

New SSH users and trials receive VPN access. SSH menu 15 grants or revokes
group membership for existing accounts (UID >= 1000). Revocation applies on
reauthentication. Use strong passwords. Copy /root/nf-profiles/*.ovpn securely.
Never copy /etc/openvpn/nf3/*.key to clients.

| Profile | Transport | Client command before connecting |
|---|---|---|
| tcp.ovpn | TCP 1194 | none |
| udp.ovpn | UDP 2200 | none |
| tls.ovpn | TLS 443 | python3 client.py tls vpn.alhoda.indevs.in |
| ws.ovpn | HTTP upgrade 80 /ovpn | python3 client.py ws vpn.alhoda.indevs.in |
| wss.ovpn | TLS upgrade 443 /ovpn | python3 client.py wss vpn.alhoda.indevs.in |

Replace the example hostname with the installed domain. Run only one wrapper
on the same computer as OpenVPN. Use Python 3.8+ (py -3 on Windows).
Keep it open while connected. The three wrapped profiles point to 127.0.0.1:11194.
The supplied wrapper uses legacy raw upgrades. Clients with Sec-WebSocket-Key
must use binary WebSocket frames. Native OpenVPN TLS control traffic on its own
does not provide the outer TLS wrapper. IPv4 only. Check IPv6 and DNS separately.
The VPN server certificate lasts 825 days and needs separate renewal from Certbot.

## Manual checks

    systemctl is-active openvpn-server@nf-tcp openvpn-server@nf-udp nf-ovpn networkfree443 nginx
    journalctl -u nf-ovpn -u openvpn-server@nf-tcp -u openvpn-server@nf-udp -n 60
    python3 -I /root/nf443-shared.py test

Check login, traffic and DNS from a remote client on each profile and repeat
SSH and Xray checks after switching SSH destinations. The V2 test covers only
existing routes. On routing reload failure the installer restores routing files.
Other installed components remain. Restore the VM snapshot for full rollback.
