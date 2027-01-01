#!/usr/bin/python3
"""Migrate NETWORKFREE's existing OpenSSH TLS listener to shared TCP 443."""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time

MAIN = Path('/etc/nginx/nginx.conf')
SITE = Path('/etc/nginx/conf.d/xray.conf')
ST = Path('/etc/stunnel/stunnel.conf')
DOMAIN = Path('/etc/xray/domain')
LOG = Path('/root/log-install.txt')
MOD = Path('/usr/lib/nginx/modules/ngx_stream_module.so')
STREAM = Path('/etc/nginx/networkfree-443.stream')
ROUTES = Path('/etc/nginx/networkfree-443.routes')
HOOK = Path('/etc/letsencrypt/renewal-hooks/deploy/networkfree443')
BACKUPS = Path('/var/backups/networkfree443')
STATE = BACKUPS / 'current.json'
FILES = [MAIN, SITE, ST, LOG, STREAM, ROUTES, HOOK]
ROOT = Path('/var/lib/networkfree443/acme')
WEB = 18443
BRIDGE = 12443
SSH_TLS = 12222


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args, capture=False, limit=45):
    return subprocess.run([str(x) for x in args], check=True, timeout=limit,
                          stdout=subprocess.PIPE if capture else None, text=True).stdout


def host(value):
    value = value.lower().rstrip('.')
    require(3 <= len(value) <= 253 and '.' in value and
            all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', x) for x in value.split('.'))
            and not value.split('.')[-1].isdigit(), 'Expected a DNS name without scheme or port.')
    return value


def stunnel(old, cert, key):
    # Select by the incoming AND outgoing sockets, not by the duplicated [dropbear] label.
    parts = re.split(r'(?m)(?=^\s*\[[^\r\n\]]+\][ \t]*$)', old, flags=0)
    replaced = 0
    for i, block in enumerate(parts):
        if re.search(r'(?im)^\s*accept\s*=\s*(?:0\.0\.0\.0:)?222\s*$', block):
            lines = [l.strip() for l in block.splitlines() if l.strip() and not l.lstrip().startswith((';','#'))]
            require(len(lines) == 3 and lines[0].lower() == '[dropbear]'
                    and re.fullmatch(r'connect\s*=\s*127\.0\.0\.1:22', lines[2], re.I),
                    'The 222 block is customized or does not target OpenSSH 22.')
            parts[i] = ('[networkfree-openssh]\n'
                        f'accept = 127.0.0.1:{SSH_TLS}\nconnect = 127.0.0.1:22\n'
                        f'cert = {cert}\nkey = {key}\nsslVersionMin = TLSv1.2\n\n')
            replaced += 1
    require(replaced == 1, 'Expected exactly one NETWORKFREE 222 -> 22 section.')
    return ''.join(parts)


def stream_config(ssh_name, ipv6):
    v6 = 'listen [::]:443 ipv6only=on;' if ipv6 else ''
    # The second loopback hop consumes PROXY v1 before stunnel sees ClientHello.
    return '''stream {
    map $ssl_preread_server_name $nf443_destination {
        @NAME@ 127.0.0.1:@BRIDGE@;
        default 127.0.0.1:@WEB@;
    }
    server {
        listen 443;
        @IPV6@
        ssl_preread on;
        preread_timeout 10s;
        proxy_connect_timeout 5s;
        proxy_timeout 1h;
        proxy_protocol on;
        proxy_pass $nf443_destination;
    }
    server {
        listen 127.0.0.1:@BRIDGE@ proxy_protocol;
        proxy_connect_timeout 5s;
        proxy_timeout 1h;
        proxy_pass 127.0.0.1:@SSH@;
    }
}
'''.replace('@NAME@', host(ssh_name)).replace('@BRIDGE@', str(BRIDGE)).replace('@IPV6@', v6).replace('@WEB@', str(WEB)).replace('@SSH@', str(SSH_TLS))


def nginx_main(old):
    require(not re.search(r'(?m)^\s*stream\s*\{', old) and str(STREAM) not in old,
            'An existing stream configuration must be reviewed first.')
    require('include /etc/nginx/conf.d/*.conf;' in old, 'Unexpected nginx.conf layout.')
    loaded = re.search(r'(?m)^\s*load_module\s+[^;]*ngx_stream_module\.so;', old)
    auto = re.search(r'(?m)^\s*include\s+/etc/nginx/modules-enabled/\*\.conf;', old)
    if not loaded and not auto and MOD.exists():
        old = f'load_module {MOD};\n' + old
    return old.rstrip() + f'\n\ninclude {STREAM};\n'


def site_config(old):
    require(len(re.findall(r'(?m)^\s*server\s*\{', old)) == 1, 'Expected one Xray server block.')
    # Keep the original 80 vhost intact and include the same locations on the TLS loopback.
    pos = re.search(r'(?m)^[ \t]*location\s+', old)
    require(pos and old.rstrip().endswith('}'), 'Cannot locate the Xray proxy locations.')
    header, routes = old[:pos.start()], old[pos.start():].rstrip()[:-1].rstrip() + '\n'
    for name in ['/vless','/vmess','/trojan-ws','/ss-ws','/vless-grpc','/vmess-grpc','/trojan-grpc','/ss-grpc','/']:
        require(re.search(r'(?m)^\s*location\s+(?:(?:=|\^~)\s+)?' + re.escape(name) + r'\s*\{', routes),
                'Missing original NETWORKFREE location ' + name)
    require('127.0.0.1:700' in routes, 'Missing SSH WebSocket backend.')
    require(re.search(r'(?m)^\s*listen\s+80\s*;', header), 'Missing listener 80.')
    require(re.search(r'(?m)^\s*listen\s+443\s+[^;]*ssl', header), 'Missing original HTTPS listener.')
    def remove_port(s, port):
        return re.sub(r'(?m)^[ \t]*listen\s+(?:\[::\]:)?' + str(port) + r'\b[^;]*;[ \t]*\n?', '', s)
    plain = remove_port(header, 443)
    secure = remove_port(plain, 80)
    require(not re.search(r'(?m)^\s*listen\s+', secure), 'Other listeners in the Xray server.')
    secure += (f'    listen 127.0.0.1:{WEB} ssl http2 proxy_protocol;\n'
               '    set_real_ip_from 127.0.0.1;\n    real_ip_header proxy_protocol;\n')
    end = f'    include {ROUTES};\n}}\n'
    return plain + end + '\n' + secure + end, routes


def acme_location(site):
    return site.replace('server {', '''server {
    location ^~ /.well-known/acme-challenge/ {
        root /var/lib/networkfree443/acme;
        default_type text/plain;
        try_files $uri =404;
    }''', 1)


def write(path, content, default_mode=0o644):
    require(not path.is_symlink(), f'Refusing to replace symlink {path}.')
    path.parent.mkdir(parents=True, exist_ok=True)
    meta = path.stat() if path.exists() else None
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        f.write(content if isinstance(content, bytes) else content.encode())
    try:
        if meta:
            os.chown(tmp, meta.st_uid, meta.st_gid)
        tmp.chmod(meta.st_mode & 0o777 if meta else default_mode)
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else None


def backup(ssh_name, web_name):
    BACKUPS.mkdir(parents=True, mode=0o700, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix=datetime.datetime.now().strftime('%Y%m%d-%H%M%S-'), dir=BACKUPS))
    for path in FILES:
        require(not path.is_symlink(), f'Refusing symlink {path}')
        if path.exists():
            shutil.copy2(path, directory / path.name)
    info = dict(backup=directory.name, ssh=ssh_name, web=web_name, phase='preparing')
    write(STATE, json.dumps(info), 0o600)
    print('Backup:', directory, flush=True)
    return info


def reload_nginx():
    run('nginx', '-t')
    run('nginx', '-s', 'reload')


def restart_stunnel():
    if Path('/etc/init.d/stunnel4').exists():
        run('/etc/init.d/stunnel4', 'restart')
    else:
        run('systemctl', 'restart', 'stunnel4.service')


def restore(state, automatic=False):
    directory = BACKUPS / state['backup']
    require(directory.parent == BACKUPS and (directory / MAIN.name).is_file(), 'No valid backup.')
    if not automatic and state.get('phase') == 'active':
        for p in FILES:
            require(digest(p) == state['hashes'][str(p)], f'{p} changed after setup. Check backups before rollback.')
    state['phase'] = 'restoring'
    write(STATE, json.dumps(state, indent=2), 0o600)
    st_changed = digest(ST) != digest(directory / ST.name)
    for p in FILES:
        source = directory / p.name
        if source.is_file():
            if digest(p) != digest(source):
                write(p, source.read_bytes(), source.stat().st_mode & 0o777)
        elif p in (HOOK, STREAM, ROUTES) and p.exists():
            p.unlink()
    reload_nginx()
    if st_changed or 'stunnel' not in listener(222):
        restart_stunnel()
    for _ in range(18):
        if ('stunnel' in listener(222) and 'nginx' in listener(443)
                and not any(listener(port) for port in (WEB, BRIDGE, SSH_TLS))):
            break
        time.sleep(0.4)
    else:
        raise RuntimeError('Previous files restored. Verify Nginx and Stunnel listeners before retrying rollback.')
    STATE.unlink()
    print('Restored previous configuration. Backup kept:', directory)


def listener(port):
    return run('ss', '-Hlnpt', 'sport', '=', ':' + str(port), capture=True).strip()


def check_names(ssh_name):
    for p in (MAIN, SITE, ST, DOMAIN):
        require(p.is_file() and not p.is_symlink(), f'Missing original NETWORKFREE file {p}.')
    web_name = host(DOMAIN.read_text().strip())
    require(ssh_name != web_name, 'SSH needs a different DNS name from ' + web_name)
    require(not any(p.exists() for p in (STREAM, ROUTES, HOOK)), 'Existing NF443 files found. Inspect before changing.')
    for port in (WEB, BRIDGE, SSH_TLS):
        require(not listener(port), f'Internal port {port} is already in use.')
    for port, process in ((22, 'sshd'), (80, 'nginx'), (443, 'nginx'), (222, 'stunnel')):
        lines = listener(port).splitlines()
        require(lines and all(process in line for line in lines),
                f'Expected {process} on TCP {port}. Review ss -lntp.')
    site_config(SITE.read_text())
    nginx_main(MAIN.read_text())
    stunnel(ST.read_text(), 'certificate', 'private-key')
    config = run('nginx', '-T', capture=True)
    total = len(re.findall(r'(?m)^\s*listen\s+(?:[^\s;]*:)?443\b', config))
    expected = len(re.findall(r'(?m)^\s*listen\s+(?:[^\s;]*:)?443\b', SITE.read_text()))
    require(total == expected, 'Additional Nginx listeners on 443 need manual review.')
    stream_precheck()
    print(f'Plan: {ssh_name}:443 -> Stunnel -> OpenSSH:22 | {web_name}:443 -> Nginx WS/gRPC', flush=True)
    return web_name


def cert_paths(ssh_name):
    base = Path('/etc/letsencrypt/live') / ssh_name
    return base / 'fullchain.pem', base / 'privkey.pem'


def cert_ready(ssh_name):
    cert, key = cert_paths(ssh_name)
    if not cert.exists() and not key.exists():
        return False
    require(cert.is_file() and key.is_file(), 'Incomplete certificate pair for SSH.')
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(cert), str(key))
    run('openssl', 'verify', '-verify_hostname', ssh_name, '-untrusted', cert, cert)
    return True


def check_webroot(ssh_name):
    directory = ROOT / '.well-known' / 'acme-challenge'
    directory.mkdir(parents=True, exist_ok=True)
    marker = os.urandom(16).hex()
    path = directory / ('nf443-' + marker)
    write(path, marker)
    try:
        response = run('curl', '-qfsS', '--max-time', '5', '--noproxy', '*',
                       '--resolve', ssh_name + ':80:127.0.0.1',
                       'http://' + ssh_name + '/.well-known/acme-challenge/' + path.name, capture=True)
        require(response == marker, 'Local HTTP certificate validation path is not working.')
    finally:
        path.unlink()


def certificate(ssh_name, issue, original_site):
    if not cert_ready(ssh_name):
        require(issue, 'No SSH certificate. Point its DNS-only A record to this server, then use --issue.')
        require(shutil.which('certbot'), 'Install certbot first.')
        ROOT.mkdir(parents=True, exist_ok=True, mode=0o755)
        if '/.well-known/acme-challenge' not in original_site:
            require('server {' in original_site, 'Cannot add the HTTP challenge handler.')
            write(SITE, acme_location(original_site))
            reload_nginx()
            time.sleep(1)
        # Reuse the permanent V1 HTTP-01 handler with or without a trailing slash.
        check_webroot(ssh_name)
        # Interactive: Certbot asks the operator for email / terms where necessary.
        run('certbot', 'certonly', '--webroot', '-w', ROOT, '--cert-name', ssh_name,
            '-d', ssh_name, '--keep-until-expiring', limit=600)
        require(cert_ready(ssh_name), 'Failed to obtain the SSH certificate.')
    return cert_paths(ssh_name)


def probe(ssh_name, web_name, reference=None):
    # First check a real verified SSH-over-TLS greeting on the public entry point.
    with socket.create_connection(('127.0.0.1', 443), 3) as raw:
        with ssl.create_default_context().wrap_socket(raw, server_hostname=ssh_name) as client:
            greeting = client.makefile('rb').readline(256)
            require(greeting.startswith(b'SSH-'), 'Missing SSH greeting through Stunnel.')
    # Pin the pre-migration certificate for the original virtual host. No client data is sent.
    current = web_fingerprint(web_name)
    if reference:
        require(current == reference, 'Original web TLS certificate changed unexpectedly.')
    require(not listener(222), 'The old 222 listener remains open.')
    for port in (WEB, BRIDGE, SSH_TLS):
        rows = listener(port).splitlines()
        require(rows and all('127.0.0.1:' + str(port) in s for s in rows), f'Unexpected listener on {port}.')
    print('PASS: TCP 443 SSH over verified TLS, original HTTPS certificate and HTTP/2 ALPN.')
    print('PASS: TCP 222 closed. All three internal listeners are loopback-only.')


def web_fingerprint(web_name):
    # This only compares local endpoints before/after migration, including a Cloudflare Origin CA.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.set_alpn_protocols(['h2'])
    with socket.create_connection(('127.0.0.1', 443), 4) as raw:
        with context.wrap_socket(raw, server_hostname=web_name) as tls:
            require(tls.selected_alpn_protocol() == 'h2', 'Existing HTTPS listener lacks HTTP/2 for gRPC.')
            return hashlib.sha256(tls.getpeercert(True)).hexdigest()


def verify_again(ssh_name, web_name, before):
    for attempt in range(12):
        try:
            probe(ssh_name, web_name, before)
            return
        except (OSError, RuntimeError):
            if attempt == 11:
                raise
            time.sleep(0.5)


def apply(ssh_name, web_name, issue):
    original = SITE.read_text()
    before = web_fingerprint(web_name)
    if not cert_ready(ssh_name):
        require(issue, 'Missing SSH certificate. Use --issue only after configuring DNS.')
    # Verify the existing routes before switching the front end.
    route_tests(web_name, before)
    state = backup(ssh_name, web_name)
    try:
        cert, key = certificate(ssh_name, issue, original)
        site, locations = site_config(original)
        # Keep the challenge path for automatic webroot renewal.
        if '/.well-known/acme-challenge' not in original:
            ROOT.mkdir(parents=True, exist_ok=True, mode=0o755)
            site = acme_location(site)
        ipv6 = bool(re.search(r'listen\s+\[::\]:443\b', original))
        write(ROUTES, locations)
        write(STREAM, stream_config(ssh_name, ipv6))
        write(SITE, site)
        write(MAIN, nginx_main(MAIN.read_text()))
        write(ST, stunnel(ST.read_text(), cert, key))
        write(HOOK, '#!/bin/sh\nset -eu\n[ "$RENEWED_LINEAGE" = "' + str(cert.parent) +
              '" ] || exit 0\nif [ -x /etc/init.d/stunnel4 ]; then\n    /etc/init.d/stunnel4 restart\n' +
              'else\n    systemctl restart stunnel4.service\nfi\n', 0o755)
        run('nginx', '-t')
        restart_stunnel()
        reload_nginx()
        verify_again(ssh_name, web_name, before)
        route_tests(web_name, before)
        if LOG.exists():
            output = re.sub(r'(?mi)^(.*?\bStunnel4\s*:\s*)222(?=\s*,\s*777)', r'\g<1>443', LOG.read_text())
            if 'SSH TLS SNI' not in output:
                output += '\n   - SSH TLS SNI              : ' + ssh_name + '\n'
            write(LOG, output)
        state.update(phase='active', fingerprint=before, hashes={str(p): digest(p) for p in FILES})
        write(STATE, json.dumps(state, indent=2), 0o600)
        print('Active. TLS client host and SNI:', ssh_name, 'port 443. Original domain:', web_name)
    except BaseException:
        print('Setup incomplete. Restoring previous files.', file=sys.stderr)
        restore(state, automatic=True)
        raise


def stream_precheck():
    # Validate the exact Nginx module and variables on the target version.
    header = nginx_main(MAIN.read_text()).split('events', 1)[0]
    modules = re.findall(r'(?m)^\s*(?:load_module\s+[^;]+|include\s+/etc/nginx/modules-enabled/\*\.conf);', header)
    with tempfile.NamedTemporaryFile(mode='w') as tmp:
        tmp.write('\n'.join(modules) + '\nevents {}\n' + stream_config('check.invalid', False))
        tmp.flush()
        try:
            run('nginx', '-t', '-q', '-c', tmp.name)
        except subprocess.CalledProcessError:
            raise RuntimeError('Nginx stream/ssl_preread test failed. Check libnginx-mod-stream and module loading.') from None


def ws_test(name, port, path, fingerprint):
    import base64
    key = base64.b64encode(os.urandom(16)).decode()
    raw = socket.create_connection(('127.0.0.1', port), 5)
    if port == 443:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        context.set_alpn_protocols(['http/1.1'])
        raw = context.wrap_socket(raw, server_hostname=name)
    with raw as client:
        if port == 443:
            require(hashlib.sha256(client.getpeercert(True)).hexdigest() == fingerprint,
                    'Unexpected local web certificate.')
        request = (f'GET {path} HTTP/1.1\r\nHost: {name}\r\nConnection: Upgrade\r\n'
                   f'Upgrade: websocket\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n')
        client.sendall(request.encode())
        with client.makefile('rb') as response:
            status = response.readline(1024)
            require(status.startswith(b'HTTP/1.1 101 '), 'WebSocket upgrade did not return 101.')
            headers = {}
            for _ in range(70):
                line = response.readline(4096)
                if line in (b'\r\n', b'\n', b''):
                    break
                k, _, v = line.partition(b':')
                headers[k.lower()] = v.strip()
            if path == '/':
                require(response.readline(256).startswith(b'SSH-'), 'No SSH greeting after the legacy HTTP upgrade.')
                return
            expected = base64.b64encode(hashlib.sha1((key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest())
            require(headers.get(b'sec-websocket-accept') == expected, 'Invalid WebSocket handshake.')


def grpc_test(name, service):
    headers = run('curl', '-q', '-sS', '--max-time', '6', '--http2', '--noproxy', '*',
                  '--resolve', name + ':443:127.0.0.1', '--cacert', '/etc/xray/xray.crt',
                  '-H', 'Content-Type: application/grpc', '-H', 'TE: trailers', '--data-binary', '',
                  '-o', '/dev/null', '-D', '-', 'https://' + name + '/' + service + '/Tun', capture=True)
    require(headers.startswith('HTTP/2 200') and 'content-type: application/grpc' in headers.lower()
            and re.search(r'(?im)^grpc-status:\s*0\s*$', headers), 'Expected a gRPC response over HTTP/2.')


def route_tests(name, pin):
    failures = []
    def test(label, action, *args):
        try:
            action(*args)
            print('PASS:', label)
        except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
            print('FAIL:', label, str(exc))
            failures.append(label)
    for port in (80, 443):
        for path in ['/vless', '/vmess', '/trojan-ws', '/ss-ws', '/']:
            label = 'legacy SSH upgrade' if path == '/' else 'WebSocket ' + path
            test(str(port) + ' ' + label, ws_test, name, port, path, pin)
    for service in ['vless-grpc', 'vmess-grpc', 'trojan-grpc', 'ss-grpc']:
        test('443 gRPC ' + service, grpc_test, name, service)
    require(not failures, 'Some upstream checks failed. Review individual services, no changes made.')
    print('Local route probes passed. Check user authentication and public access separately.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['check', 'apply', 'test', 'rollback'])
    parser.add_argument('name', nargs='?', help='New SSH SNI name')
    parser.add_argument('--issue', action='store_true', help='Use Certbot webroot for the SSH certificate')
    args = parser.parse_args()
    require(os.geteuid() == 0, 'Run as root on the NETWORKFREE host.')
    require(not args.issue or args.command == 'apply', '--issue only works with apply.')
    if args.command != 'check':
        lock = open('/run/networkfree443.lock', 'a')
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    if args.command in ('rollback', 'test'):
        require(STATE.is_file(), 'There is no recorded migration here.')
        state = json.loads(STATE.read_text())
        if args.command == 'rollback':
            restore(state)
        else:
            require(state.get('phase') == 'active', 'Migration incomplete. Use rollback.')
            # The web certificate may have renewed since installation.
            anchor = Path('/etc/xray/xray.crt').read_text().split('-----END CERTIFICATE-----')[0]
            pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(anchor + '-----END CERTIFICATE-----')).hexdigest()
            probe(state['ssh'], state['web'], pin)
            route_tests(state['web'], pin)
        return
    require(not STATE.exists(), 'A migration is recorded. Run test or rollback. No changes.')
    require(args.name, 'Supply an SSH hostname.')
    ssh_name = host(args.name)
    web_name = check_names(ssh_name)
    if args.command == 'check':
        web_fingerprint(web_name)
        print('SSH certificate:', 'ready' if cert_ready(ssh_name) else 'not yet issued')
        print('Stream module:', MOD if MOD.exists() else 'check nginx -V or install libnginx-mod-stream')
        print('Read-only check complete. Check the external DNS and firewall separately.')
        return
    apply(ssh_name, web_name, args.issue)


if __name__ == '__main__':
    os.environ['PATH'] = '/usr/sbin:/usr/bin:/sbin:/bin'
    os.umask(0o022)
    try:
        main()
    except (RuntimeError, OSError, subprocess.SubprocessError, ValueError, KeyboardInterrupt) as error:
        print('ERROR:', error, file=sys.stderr)
        sys.exit(1)
