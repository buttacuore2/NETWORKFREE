import re
import time
import fcntl
import hashlib
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

base = Path('/etc/nginx')
cfg = base / 'networkfree-443.haproxy'
routes = base / 'networkfree-443.routes'
site = base / 'conf.d/xray.conf'
state = Path('/var/backups/networkfree443/current.json')
lock = open('/run/networkfree443.lock', 'a')
fcntl.flock(lock, fcntl.LOCK_EX)
info = json.loads(state.read_text())
if info['phase'] != 'active':
    raise SystemExit('Shared 443 must be active first')
for p in (cfg, routes, site):
    if hashlib.sha256(p.read_bytes()).hexdigest() != info['hashes'][str(p)]:
        raise SystemExit('Unexpected local edits: ' + str(p))
orig = cfg.read_text()
old = routes.read_text()
marker = '    use_backend web_http if'
if 'backend nf_ovpn' not in orig:
    if orig.count(marker) != 1 or '/ovpn' in old:
        raise SystemExit('Review existing routing rules')
    updated = orig.replace(marker, '''    acl ovpn_reset req.payload(2,1) -m bin 38 50
    acl ovpn_size req.payload(0,2),hex -m reg ^0[0-9A-Fa-f]
    use_backend nf_ovpn if ovpn_reset ovpn_size
''' + marker) + '''
backend nf_ovpn
    server vpn 127.0.0.1:1194
'''
else:
    updated = orig
    if 'location = /ovpn ' not in old or 'use_backend nf_ovpn' not in orig:
        raise SystemExit('Incomplete V3 configuration')
if 'tune.ssl.default-dh-param' not in updated:
    if updated.count('global\n') != 1:
        raise SystemExit('Unexpected HAProxy global section')
    updated = updated.replace('global\n', 'global\n    tune.ssl.default-dh-param 2048\n', 1)
location = """
location = /ovpn {
    if ($http_upgrade !~* "^websocket$") { return 426; }
    set $vpn_port 701;
    if ($http_sec_websocket_key != "") { set $vpn_port 702; }
    proxy_pass http://127.0.0.1:$vpn_port;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_buffering off;
    proxy_read_timeout 1h;
}
"""

candidate = old
if 'location = /ovpn ' not in old:
    candidate += location
if '# NF31 BEGIN' not in old:
    import re
    if re.search(r'(?m)^\s*location\s+=\s+/(?:ssh|\w+\.ovpn)?\s*\{', old):
        raise SystemExit('Conflicting exact locations')
    candidate += '\n# NF31 BEGIN\n'
    candidate += location.replace('/ovpn ', '/ssh ')
    candidate += """
location = / {
    set $root_port 700;
    if ($http_upgrade ~* "^websocket$") { set $root_port 701; }
    proxy_pass http://127.0.0.1:$root_port;
    proxy_http_version 1.1;
    proxy_set_header Host $http_host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 1h;
    proxy_buffering off;
}
"""
    for mode in ('tcp','udp','tls','ws','wss'):
        candidate += """
location = /%s.ovpn {
    if ($scheme != https) { return 404; }
    alias /var/lib/nf31-public/%s.ovpn;
    default_type application/x-openvpn-profile;
    add_header Content-Disposition 'attachment; filename="%s.ovpn"';
    add_header Cache-Control "no-store";
    add_header X-Content-Type-Options nosniff;
}
""" % (mode, mode, mode)
    candidate += '# NF31 END\n'
# Legacy GET upgrades can use an absolute ws(s) URI and a custom
# Upgrade token. Normalize the upstream URI, never the destination host.
# Keep ordinary HTTP, exact Xray routes and framed /ovpn and /ssh intact.
if '# NF31 flexible GET' not in candidate:
    import re
    for endpoint in ('/ovpn', '/ssh'):
        start = candidate.index('location = ' + endpoint + ' {')
        end = candidate.index('\n}', start)
        block = candidate[start:end]
        guard = 'if ($http_upgrade !~* "^websocket$") { return 426; }'
        if guard not in block or '127.0.0.1:$vpn_port;' not in block:
            raise SystemExit('Unexpected route ' + endpoint)
        block = block.replace(guard, 'if ($http_upgrade = "") { return 426; }')
        block = block.replace('127.0.0.1:$vpn_port;', '127.0.0.1:$vpn_port' + endpoint + ';')
        candidate = candidate[:start] + block + candidate[end:]
    # Both the root and otherwise unmatched paths use the existing
    # raw SSH/OpenVPN classifier. Do not pass arbitrary paths to it.
    for pattern, previous in (
        (r'(?m)^location = /\s*\{', 'proxy_pass http://127.0.0.1:$root_port;'),
        (r'(?m)^location /\s*\{', 'proxy_pass http://127.0.0.1:700;'),
    ):
        match = re.search(pattern, candidate)
        if not match:
            raise SystemExit('Missing default location')
        start = match.end()
        end = candidate.index('\n}', start)
        block = candidate[start:end]
        if previous not in block:
            raise SystemExit('Unexpected default proxy')
        if '$root_port' in previous:
            block = block[block.index(previous):]
        block = block.replace(previous, """
    set $nf_target "700";
    set $nf_upgrade "$request_method:$http_upgrade";
    if ($nf_upgrade ~ "^GET:.+") { set $nf_target "701/"; }
    proxy_pass http://127.0.0.1:$nf_target;""")
        candidate = candidate[:start] + block + candidate[end:]
    candidate += '# NF31 flexible GET\n'
ssh_policy = base / 'networkfree-ssh.inc'
if not ssh_policy.exists():
    with ssh_policy.open('x') as out:
        out.write('set $nf_ssh_port 69;\nif ($scheme = https) { set $nf_ssh_port 69; }\n')
if 'include /etc/nginx/networkfree-ssh.inc;' not in candidate:
    import re
    candidate, count = re.subn(
        r'(?m)^(\s*)proxy_pass http://127\.0\.0\.1:\$(nf_target|vpn_port)([^;]*);',
        r'\1proxy_set_header X-Real-Host "127.0.0.1:$nf_ssh_port";\n\1proxy_pass http://127.0.0.1:$\2\3;',
        candidate)
    if count != 4:
        raise SystemExit('Expected four managed SSH/VPN locations')
    candidate = 'include /etc/nginx/networkfree-ssh.inc;\n' + candidate
before = site.read_text()
after = before
def listening(port):
    return subprocess.check_output(['ss','-Hlnpt','sport = :%d' % port],text=True).strip()
for port in (() if 'shared_ports' in info else (8080, 8880)):
    marker = '# NF HTTP %d' % port
    if marker in before:
        continue
    if listening(port) or re.search(r'(?m)^\s*listen\s+(?:\S+:)?%d\b' % port, before):
        raise SystemExit('TCP %d already in use. No listeners changed.' % port)
    pattern = r'(?m)^([ \t]*listen[ \t]+(?:\[::\]:)?)80\b([ \t]*[^;\n]*;)'
    def extra(m):
        return m[0] + '\n' + m[1] + str(port) + m[2] + ' ' + marker
    after, count = re.subn(pattern, extra, after)
    if not count or count > 2:
        raise SystemExit('Unexpected HTTP listener layout')
if candidate == old and updated == orig and before == after:
    raise SystemExit(0)
backup = Path(tempfile.mkdtemp(dir=state.parent, prefix='before-ovpn-'))
print('Routing backup:', backup)
for p in (cfg, routes, site, state):
    shutil.copy2(p, backup / p.name)
reloads = [['systemctl','reload','nginx']]
if updated != orig:
    reloads.insert(0, ['systemctl','reload','networkfree443'])
try:
    if updated != orig:
        cfg.write_text(updated)
    if candidate != old:
        routes.write_text(candidate)
    if after != before:
        site.write_text(after)
    for cmd in [['haproxy','-c','-f',str(cfg)], ['nginx','-t']] + reloads:
        subprocess.run(cmd, check=True)
    for attempt in range(25):
        if all('nginx' in listening(port) for port in info.get('shared_ports',[[8080,8880]])[0]):
            break
        time.sleep(0.2)
    else:
        raise RuntimeError('Nginx did not bind both new ports')
    for p in (cfg, routes, site):
        info['hashes'][str(p)] = hashlib.sha256(p.read_bytes()).hexdigest()
    state.write_text(json.dumps(info, indent=2))
except BaseException:
    for p in (cfg, routes, site, state):
        shutil.copy2(backup / p.name, p)
    for cmd in reloads:
        subprocess.run(cmd)
    raise
