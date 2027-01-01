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
state = Path('/var/backups/networkfree443/current.json')
lock = open('/run/networkfree443.lock', 'a')
fcntl.flock(lock, fcntl.LOCK_EX)
info = json.loads(state.read_text())
if info['phase'] != 'active':
    raise SystemExit('Shared 443 must be active first')
for p in (cfg, routes):
    if hashlib.sha256(p.read_bytes()).hexdigest() != info['hashes'][str(p)]:
        raise SystemExit('Unexpected local edits: ' + str(p))
if 'backend nf_ovpn' in cfg.read_text() and 'location = /ovpn ' in routes.read_text():
    raise SystemExit(0)
orig = cfg.read_text()
marker = '    use_backend web_http if'
if orig.count(marker) != 1 or '/ovpn' in routes.read_text():
    raise SystemExit('Review existing routing rules')
updated = orig.replace(marker, '''    # TCP length prefix followed by client hard reset V2 or V3, key id zero.
    acl ovpn_reset req.payload(2,1) -m bin 38 50
    acl ovpn_size req.payload(0,2),hex -m reg ^0[0-9A-Fa-f]
    use_backend nf_ovpn if ovpn_reset ovpn_size
''' + marker) + '''
backend nf_ovpn
    server vpn 127.0.0.1:1194
'''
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
backup = Path(tempfile.mkdtemp(dir=state.parent, prefix='before-ovpn-'))
print('Routing backup:', backup)
for p in (cfg, routes, state):
    shutil.copy2(p, backup / p.name)
reloads = [['systemctl','reload','networkfree443'], ['systemctl','reload','nginx']]
try:
    cfg.write_text(updated)
    routes.write_text(routes.read_text() + location)
    for cmd in [['haproxy','-c','-f',str(cfg)], ['nginx','-t']] + reloads:
        subprocess.run(cmd, check=True)
    for p in (cfg, routes):
        info['hashes'][str(p)] = hashlib.sha256(p.read_bytes()).hexdigest()
    state.write_text(json.dumps(info, indent=2))
except BaseException:
    for p in (cfg, routes, state):
        shutil.copy2(backup / p.name, p)
    for cmd in reloads:
        subprocess.run(cmd)
    raise
