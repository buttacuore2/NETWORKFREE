"""Optional local checks only. No credentials or changes to service configuration."""
import json
import os
import socket
import ssl
from pathlib import Path

host = Path('/etc/xray/domain').read_text().strip()
context = ssl.create_default_context()
context.set_alpn_protocols(['http/1.1'])


ws,tls = json.loads(Path('/var/backups/networkfree443/current.json').read_text()).get('shared_ports',[[80,8080,8880],[443]])

def connect(port):
    s = socket.create_connection(('127.0.0.1', port), 6)
    return context.wrap_socket(s, server_hostname=host) if port in tls else s


def probe(port, path, vpn):
    with connect(port) as s, s.makefile('rb') as stream:
        if path:
            s.sendall(('GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\n'
                       'Connection: Upgrade\r\n\r\n' % (path, host)).encode())
            if not stream.readline().startswith(b'HTTP/1.1 101 '):
                raise RuntimeError('Upgrade failed')
            for _ in range(64):
                if stream.readline(4096) == b'\r\n':
                    break
            else:
                raise RuntimeError('Missing end of headers')
        if vpn:
            # Initial OpenVPN client reset. Stop before user authentication.
            s.sendall(b'\x00\x0e\x38' + os.urandom(8) + bytes(5))
            reply = stream.read(3)
            if len(reply) != 3 or reply[2] >> 3 != 8:
                raise RuntimeError('No OpenVPN V2 server reset')
        elif stream.read(4) != b'SSH-':
            raise RuntimeError('Missing SSH banner')


failed = 0
for port in ws + tls:
    cases = [('/', False), ('/', True), ('/ssh', False), ('/ovpn', True)]
    if port in tls:
        cases.append(('', True))
    for path, vpn in cases:
        label = (port, path or 'outer TLS', 'OpenVPN' if vpn else 'SSH')
        try:
            probe(port, path, vpn)
            print('PASS', *label)
        except Exception as error:
            print('FAIL', *label, error)
            failed += 1
raise SystemExit(int(bool(failed)))
