#!/usr/bin/python3
"""Share NETWORKFREE TCP 443 with SSH/TLS without requiring SNI. Keep 222."""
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
WEB, BRIDGE, PREVIEW = 18443, 12443, 14443
UNIT = Path('/etc/systemd/system/networkfree443.service')
CFG = Path('/etc/nginx/networkfree-443.haproxy')
CA = Path('/etc/nginx/networkfree-443.stunnel.crt')
LOADER = Path('/usr/local/sbin/networkfree443-cert')
PEM = '/run/networkfree443/server.pem'
CREATED = [STREAM, ROUTES, HOOK, UNIT, CFG, CA, LOADER]
FILES = [MAIN, SITE] + CREATED
SERVICE = UNIT.name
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



def stream_config(ipv6, preview=False):
    binds = 'listen 127.0.0.1:14443;' if preview else 'listen 443;'
    if ipv6 and not preview:
        binds += '\n        listen [::]:443 ipv6only=on;'
    return '''stream {
    server {
        ''' + binds + '''
        proxy_protocol on;
        proxy_connect_timeout 4s;
        proxy_timeout 1h;
        proxy_pass 127.0.0.1:12443;
    }
}
'''


def haproxy(name):
    # Preserve HTTP/2 and HTTP/1.1 negotiation on the internal TLS leg.
    tls = ('127.0.0.1:18443 send-proxy ssl verify required ca-file /etc/ssl/certs/ca-certificates.crt'
           ' verifyhost ' + name + ' sni str(' + name + ') alpn ')
    return f'''global
    user haproxy
    group haproxy
    maxconn 4096
defaults
    mode tcp
    timeout connect 5s
    timeout client 1h
    timeout server 1h
frontend shared_tls
    bind 127.0.0.1:12443 accept-proxy ssl crt {PEM} alpn h2,http/1.1 ssl-min-ver TLSv1.2
    tcp-request inspect-delay 3s
    acl http2 ssl_fc_alpn -m str h2
    acl ssh_client req.payload(0,4) -m str SSH-
    tcp-request content accept if {{ req.len ge 4 }}
    use_backend openssh_tls if ssh_client
    use_backend web_h2 if http2 {{ req.len gt 0 }}
    use_backend web_http if {{ req.len gt 0 }}
    # Server-first SSH clients wait for a banner without sending a byte.
    default_backend openssh_tls
backend web_h2
    server nginx_h2 {tls}h2
backend web_http
    server nginx_http {tls}http/1.1
backend openssh_tls
    server stunnel 127.0.0.1:222 ssl verify required ca-file {CA}
'''


def install_router(name):
    cert = run('openssl', 'x509', '-in', '/etc/stunnel/stunnel.pem', capture=True)
    write(CA, cert)
    write(CFG, haproxy(name))
    write(LOADER, '''#!/bin/sh
set -eu
umask 077
cd /run/networkfree443
cat /etc/xray/xray.crt /etc/xray/xray.key > server.pem.new
mv -f server.pem.new server.pem
''', 0o700)
    write(UNIT, f'''[Unit]
Description=NETWORKFREE shared TLS router
After=network.target stunnel4.service
Before=nginx.service
[Service]
Type=notify
RuntimeDirectory=networkfree443
RuntimeDirectoryMode=0700
ExecStartPre={LOADER}
ExecStartPre=/usr/sbin/haproxy -c -f {CFG}
ExecStart=/usr/sbin/haproxy -Ws -f {CFG}
ExecReload={LOADER}
ExecReload=/usr/sbin/haproxy -c -f {CFG}
ExecReload=/bin/kill -USR2 $MAINPID
Restart=on-failure
RestartSec=3
[Install]
WantedBy=multi-user.target
''')
    write(HOOK, '#!/bin/sh\nset -eu\n[ "$RENEWED_LINEAGE" = "/etc/letsencrypt/live/' +
          name + '" ] || exit 0\nsystemctl reload networkfree443.service\n', 0o755)
    run('systemctl', 'daemon-reload')
    try:
        run('systemctl', 'start', SERVICE)
    except subprocess.CalledProcessError:
        subprocess.run(['journalctl', '-u', SERVICE, '-n', '15', '--no-pager'])
        raise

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
    return plain + end + '\n' + secure + end, routes, secure + end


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


def backup(web_name):
    BACKUPS.mkdir(parents=True, mode=0o700, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix=datetime.datetime.now().strftime('%Y%m%d-%H%M%S-'), dir=BACKUPS))
    for path in FILES:
        require(not path.is_symlink(), f'Refusing symlink {path}')
        if path.exists():
            shutil.copy2(path, directory / path.name)
    info = dict(mode='shared-v2', backup=directory.name, web=web_name, phase='preparing')
    write(STATE, json.dumps(info), 0o600)
    print('Backup:', directory, flush=True)
    return info


def reload_nginx():
    run('nginx', '-t')
    run('nginx', '-s', 'reload')




def restore(state, automatic=False):
    require(state.get('mode') == 'shared-v2', 'Incompatible migration. Use its original rollback tool.')
    directory = BACKUPS / state['backup']
    require(directory.parent == BACKUPS and (directory / MAIN.name).is_file(), 'Missing backup.')
    if not automatic and state['phase'] == 'active':
        for path in FILES:
            require(state['hashes'][str(path)] == digest(path), f'Changed after activation: {path}. Review backup first.')
    state['phase'] = 'restoring'
    write(STATE, json.dumps(state), 0o600)
    for path in (MAIN, SITE):
        write(path, (directory / path.name).read_bytes())
    reload_nginx()
    time.sleep(1)
    for _ in range(20):
        if not listener(WEB) and not listener(PREVIEW) and 'nginx' in listener(443):
            break
        time.sleep(.4)
    else:
        raise RuntimeError('Check Nginx reload. Router retained until rollback completes.')
    if UNIT.exists():
        run('systemctl', 'daemon-reload')
        run('systemctl', 'disable', '--now', SERVICE)
    for path in CREATED:
        if path.exists():
            path.unlink()
    run('systemctl', 'daemon-reload')
    if state.get('added_display_port'):
        sync_display(state, False)
    STATE.unlink()
    print('Restored original Nginx. Stunnel configuration unchanged. Backup:', directory)

def listener(port):
    return run('ss', '-Hlnpt', 'sport', '=', ':' + str(port), capture=True).strip()


def check_names():
    for p in (MAIN, SITE, ST, DOMAIN):
        require(p.is_file() and not p.is_symlink(), f'Missing original NETWORKFREE file {p}.')
    web_name = host(DOMAIN.read_text().strip())
    require(not any(p.exists() or p.is_symlink() for p in CREATED), 'Existing NF443 files found. Inspect before changing.')
    for port in (WEB, BRIDGE, PREVIEW):
        require(not listener(port), f'Internal port {port} is already in use.')
    for port, process in ((22, 'sshd'), (80, 'nginx'), (443, 'nginx'), (222, 'stunnel')):
        lines = listener(port).splitlines()
        require(lines and all(process in line for line in lines),
                f'Expected {process} on TCP {port}. Review ss -lntp.')
    site_config(SITE.read_text())
    nginx_main(MAIN.read_text())
    require(re.search(r'(?im)^\s*accept\s*=\s*222\s+connect\s*=\s*127\.0\.0\.1:22\s*$', ST.read_text()), 'Expected Stunnel TCP 222 -> 22.')
    require(Path('/usr/sbin/haproxy').is_file(), 'Install haproxy first.')
    require(SERVICE not in run('systemctl', 'list-unit-files', '--no-legend', capture=True), 'Existing router unit.')
    require(not Path('/run/networkfree443').exists(), 'Runtime directory already exists.')
    config = run('nginx', '-T', capture=True)
    total = len(re.findall(r'(?m)^\s*listen\s+(?:[^\s;]*:)?443\b', config))
    expected = len(re.findall(r'(?m)^\s*listen\s+(?:[^\s;]*:)?443\b', SITE.read_text()))
    require(total == expected, 'Additional Nginx listeners on 443 need manual review.')
    stream_precheck()
    print('Plan: shared TCP 443 -> existing Stunnel:222 or Nginx HTTPS. No new hostname.')
    return web_name


def web_fingerprint(web_name, port=443):
    # This only compares local endpoints before/after migration, including a Cloudflare Origin CA.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.set_alpn_protocols(['h2'])
    with socket.create_connection(('127.0.0.1', port), 4) as raw:
        with context.wrap_socket(raw, server_hostname=web_name) as tls:
            require(tls.selected_alpn_protocol() == 'h2', 'Existing HTTPS listener lacks HTTP/2 for gRPC.')
            return hashlib.sha256(tls.getpeercert(True)).hexdigest()


def stream_precheck():
    # Validate the exact Nginx module and variables on the target version.
    header = nginx_main(MAIN.read_text()).split('events', 1)[0]
    modules = re.findall(r'(?m)^\s*(?:load_module\s+[^;]+|include\s+/etc/nginx/modules-enabled/\*\.conf);', header)
    with tempfile.NamedTemporaryFile(mode='w') as tmp:
        tmp.write('\n'.join(modules) + '\nevents {}\n' + stream_config(False))
        tmp.flush()
        try:
            run('nginx', '-t', '-q', '-c', tmp.name)
        except subprocess.CalledProcessError:
            raise RuntimeError('Nginx stream test failed. Check libnginx-mod-stream and module loading.') from None


def ws_test(name, port, path, fingerprint):
    import base64
    key = base64.b64encode(os.urandom(16)).decode()
    raw = socket.create_connection(('127.0.0.1', TLS_PORT if port == 443 else port), 5)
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
                  '--connect-to', name + ':443:127.0.0.1:' + str(TLS_PORT), '--cacert', '/etc/xray/xray.crt',
                  '-H', 'Content-Type: application/grpc', '-H', 'TE: trailers', '--data-binary', '',
                  '-o', '/dev/null', '-D', '-', 'https://' + name + '/' + service + '/Tun', capture=True)
    require(headers.startswith('HTTP/2 200') and 'content-type: application/grpc' in headers.lower()
            and re.search(r'(?im)^grpc-status:\s*0\s*$', headers), 'Expected a gRPC response over HTTP/2.')


def shared_ports():
    if STATE.exists():
        configured = json.loads(STATE.read_text()).get('shared_ports')
        if configured:
            return configured
    return ([80,8080,8880] if '# NF HTTP 8880' in SITE.read_text() else [80]), [443]


def route_tests(name, pin):
    failures = []
    def test(label, action, *args):
        try:
            action(*args)
            print('PASS:', label)
        except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
            print('FAIL:', label, str(exc))
            failures.append(label)
    for port in shared_ports()[0] + [443]:
        for path in ['/vless', '/vmess', '/trojan-ws', '/ss-ws', '/']:
            label = 'legacy SSH upgrade' if path == '/' else 'WebSocket ' + path
            test(str(TLS_PORT if port == 443 else port) + ' ' + label, ws_test, name, port, path, pin)
    for service in ['vless-grpc', 'vmess-grpc', 'trojan-grpc', 'ss-grpc']:
        test(str(TLS_PORT) + ' gRPC ' + service, grpc_test, name, service)
    require(not failures, 'Some upstream checks failed. Review individual services.')
    print('Local route probes passed. Check user authentication and public access separately.')




TLS_PORT = 443


def pin():
    text = Path('/etc/xray/xray.crt').read_text().split('-----END CERTIFICATE-----')[0]
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(text + '-----END CERTIFICATE-----')).hexdigest()


def check_ssh(name, port, expected, send_first):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    # Still require a trusted chain, the expected hostname and the exact leaf without sending SNI.
    with socket.create_connection(('127.0.0.1', port), 8) as raw:
        with ctx.wrap_socket(raw, server_hostname=None) as tls:
            ssl.match_hostname(tls.getpeercert(), name)
            require(hashlib.sha256(tls.getpeercert(True)).hexdigest() == expected, 'SSH certificate mismatch')
            if send_first:
                tls.sendall(b'SSH-2.0-NetworkFreeProbe\r\n')
            banner = tls.makefile('rb').readline(256)
            require(banner.startswith(b'SSH-'), 'SSH banner missing.')
    print('PASS: SSH without SNI on', port, 'client first' if send_first else 'server first')
    return banner


def probes(name, port, expected, ssh=True):
    global TLS_PORT
    TLS_PORT = port
    require(web_fingerprint(name, port) == expected, 'Web certificate mismatch.')
    route_tests(name, expected)
    if ssh:
        for key in (WEB, BRIDGE):
            rows = listener(key).splitlines()
            require(rows and all('127.0.0.1:' + str(key) in row for row in rows), 'Check local socket ' + str(key))
        require('stunnel' in listener(222), 'Original Stunnel 222 is missing.')
        check_ssh(name, port, expected, True)
        check_ssh(name, port, expected, False)


def apply(name, expected):
    original = SITE.read_text()
    final_site, locations, internal = site_config(original)
    ipv6 = bool(re.search(r'listen\s+\[::\]:443\b', original))
    config = nginx_main(MAIN.read_text())
    state = backup(name)
    try:
        install_router(name)
        write(ROUTES, locations)
        write(STREAM, stream_config(ipv6, preview=True))
        write(SITE, original.rstrip() + '\n\n' + internal)
        write(MAIN, config)
        reload_nginx()
        time.sleep(1)
        print('Local preview. Public 443 still uses the previous site.', flush=True)
        probes(name, PREVIEW, expected)
        run('systemctl', 'enable', SERVICE)
        write(STREAM, stream_config(ipv6))
        write(SITE, final_site)
        reload_nginx()
        time.sleep(1)
        require(not listener(PREVIEW), 'Nginx still serves the preview socket.')
        probes(name, 443, expected)
        state.update(phase='active', hashes={str(p): digest(p) for p in FILES})
        write(STATE, json.dumps(state, indent=2), 0o600)
        sync_display(state, True)
        print('Shared TCP 443 is active. Stunnel 222 remains available.')
    except BaseException:
        print('Activation incomplete. Restoring previous configuration.', file=sys.stderr)
        restore(state, automatic=True)
        raise


def display_ports(state, active):
    # usernew and trial read the Stunnel4 field on each invocation.
    require(LOG.is_file() and not LOG.is_symlink(), 'Missing or unsafe /root/log-install.txt')
    raw = LOG.read_bytes()
    matches = list(re.finditer(rb'(?m)^([ \t]*-[ \t]+Stunnel4[ \t]*:[ \t]*)([0-9, \t]+)(?=\r?$)', raw))
    require(len(matches) == 1, 'Expected one Stunnel4 row in log-install.txt')
    row = matches[0]
    ports = [item.strip() for item in row[2].split(b',')]
    if active:
        if b'443' in ports:
            print('SSL/TLS already includes 443.')
            return
        require(b'222' in ports, 'Missing Stunnel 222 in account port list.')
        backup_file = BACKUPS / state['backup'] / 'log-install.before-443'
        if not backup_file.exists():
            write(backup_file, raw, 0o600)
        state['added_display_port'] = True
        write(STATE, json.dumps(state, indent=2), 0o600)
        value = b'443, ' + row[2]
    else:
        if not row[2].startswith(b'443, '):
            return
        value = row[2][5:]
    write(LOG, raw[:row.start(2)] + value + raw[row.end(2):])
    print('SSL/TLS: ' + value.decode('ascii'))


def sync_display(state, active):
    try:
        display_ports(state, active)
    except (OSError, RuntimeError) as exc:
        print('Account display unchanged:', exc, file=sys.stderr)


def route(state, target):
    labels = {'222': 'OpenSSH (22)', '777': 'Dropbear (109)'}
    require(not CFG.is_symlink() and digest(CFG) == state['hashes'][str(CFG)],
            'Router configuration changed outside this tool. Review before switching.')
    original = CFG.read_text()
    pattern = r'(?m)^    server stunnel 127\.0\.0\.1:(222|777) ssl '
    found = list(re.finditer(pattern, original))
    require(len(found) == 1, 'Expected one managed Stunnel destination.')
    match = found[0]
    old = match[1]
    print('SSH TLS',shared_ports()[1],'->', old, '->', labels[old])
    if target == 'status':
        return
    if target == 'menu':
        print('\033[100;33m    NF SSH TLS ROUTING    \033[0m')
        print('Applies to all new SSH/TLS connections on all TLS ports.')
        print(' [\033[36m•1\033[0m] 222 -> OpenSSH (\033[32mdefault\033[0m)')
        print(' [\033[36m•2\033[0m] 777 -> Dropbear')
        print(' [\033[31m•0\033[0m] Back')
        choice = input('Select [0-2]: ').strip()
        if choice == '0':
            return
        require(choice in ('1', '2'), 'Invalid selection.')
        target = {'1': '222', '2': '777'}[choice]
    if target == old:
        print('Already selected.')
        return
    run('systemctl', 'is-active', '--quiet', SERVICE)
    require('stunnel' in listener(int(target)), 'Target Stunnel listener is unavailable.')
    expected = b'OpenSSH' if target == '222' else b'dropbear'
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.load_verify_locations(cafile=str(CA))
    with socket.create_connection(('127.0.0.1', int(target)), 6) as raw:
        with ctx.wrap_socket(raw, server_hostname=None) as client:
            banner = client.makefile('rb').readline(256)
            require(expected.lower() in banner.lower(), 'Unexpected SSH server on target port.')
    candidate = original[:match.start(1)] + target + original[match.end(1):]
    with tempfile.NamedTemporaryFile(mode='w', dir=CFG.parent) as tmp:
        tmp.write(candidate)
        tmp.flush()
        run('/usr/sbin/haproxy', '-c', '-f', tmp.name)
    previous = STATE.read_bytes()
    try:
        write(CFG, candidate)
        run('systemctl', 'reload', SERVICE)
        for attempt in range(5):
            time.sleep(.6)
            try:
                reached = check_ssh(state['web'], shared_ports()[1][0], pin(), True)
                if expected.lower() in reached.lower():
                    break
            except (OSError, RuntimeError):
                pass
        else:
            raise RuntimeError('Shared TLS did not reach the selected SSH server.')
        probes(state['web'], shared_ports()[1][0], pin())
        state['hashes'][str(CFG)] = digest(CFG)
        write(STATE, json.dumps(state, indent=2), 0o600)
    except BaseException:
        print('Switch failed. Restoring previous route.', file=sys.stderr)
        write(CFG, original)
        write(STATE, previous, 0o600)
        run('systemctl', 'reload', SERVICE)
        raise
    print('Saved SSH TLS',shared_ports()[1],'->', target, '->', labels[target])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['check', 'apply', 'test', 'ports', 'route', 'rollback'])
    parser.add_argument('target', nargs='?', default='menu', choices=['menu', 'status', '222', '777'])
    args = parser.parse_args()
    require(os.geteuid() == 0, 'Run as root.')
    with open('/run/networkfree443.lock', 'a') as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.command in ('rollback', 'test', 'ports', 'route'):
            require(STATE.is_file(), 'No existing migration.')
            state = json.loads(STATE.read_text())
            if args.command == 'rollback':
                restore(state)
            else:
                require(state.get('mode') == 'shared-v2' and state['phase'] == 'active', 'Not active.')
                if args.command == 'route':
                    route(state, args.target)
                elif args.command == 'ports':
                    run('systemctl', 'is-active', '--quiet', SERVICE)
                    require('nginx' in listener(shared_ports()[1][0]) and 'stunnel' in listener(222), 'Check 443 and 222 first.')
                    display_ports(state, True)
                else:
                    for active_port in shared_ports()[1]:
                        probes(state['web'], active_port, pin())
            return
        require(not STATE.exists(), 'Existing migration found. Use its original tool.')
        name = check_names()
        expected = pin()
        probes(name, 443, expected, ssh=False)
        if args.command == 'apply':
            apply(name, expected)
        else:
            print('Baseline passed. No service configuration changed.')


if __name__ == '__main__':
    os.environ['PATH'] = '/usr/sbin:/usr/bin:/sbin:/bin'
    os.umask(0o022)
    try:
        main()
    except (RuntimeError, OSError, subprocess.SubprocessError, ValueError, KeyboardInterrupt) as error:
        print('ERROR:', error, file=sys.stderr)
        sys.exit(1)
