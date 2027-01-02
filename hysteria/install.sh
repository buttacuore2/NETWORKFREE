#!/bin/bash
set -Eeuo pipefail
umask 077
[[ $EUID == 0 && $(uname -m) == x86_64 ]]
D=/etc/nf-hysteria
P=/usr/local/sbin/nf-ports.py
test -s "$P"
test -s /usr/bin/m-sshovpn
host=$(cat /etc/xray/domain)
openssl x509 -in /etc/xray/xray.crt -noout -checkend 0
openssl verify -verify_hostname "$host" -untrusted /etc/xray/xray.crt /etc/xray/xray.crt
tmp=$(mktemp -d /root/nf-hy.XXXXXXXX)
echo "Backup $tmp"
for unit in nf-hysteria nf-hy-range; do if [[ -f /etc/systemd/system/$unit.service ]]; then cp -a /etc/systemd/system/$unit.service "$tmp/"; fi; done
cp -a /usr/bin/m-sshovpn "$P" "$tmp/"
if [[ -d $D ]]; then cp -a "$D" "$tmp/"; fi
cat >"$tmp/hy-menu" <<'MENU'
#!/bin/bash
set -eu
umask 077
cd /etc/nf-hysteria
while true; do
    printf '\n\033[100;33m    NF UDP HYSTERIA    \033[0m\n'
    python3 -I /usr/local/sbin/nf-hy-settings.py status || true
    printf ' [\033[36m•1\033[0m] Allow existing SSH user\n [\033[36m•2\033[0m] Revoke at next login\n [\033[36m•3\033[0m] List authorized SSH users\n [\033[36m•4\033[0m] Service status\n [\033[36m•5\033[0m] Show Obfs\n [\033[36m•6\033[0m] Change Obfs\n [\033[36m•7\033[0m] Disable Obfs\n [\033[36m•8\033[0m] Change Hysteria version\n [\033[36m•9\033[0m] Change UDP ports\n [\033[31m•0\033[0m] Back\n'
    read -rp ' Select > ' a
    case $a in
    0) exit ;;
    1|2)
        read -rp ' SSH username > ' u
        [[ $u =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || continue
        if [[ $a == 2 ]]; then gpasswd -d "$u" nf-hy || true; continue; fi
        uid=$(id -u "$u") || continue
        ((uid>=1000 && uid<65534)) || continue
        usermod -aG nf-hy -- "$u" || continue
        printf ' Auth  %s:<SSH password>\n' "$u"
        ;;
    3) getent group nf-hy | cut -d: -f4 | tr ',' '\n' ;;
    4) systemctl status nf-hysteria --no-pager || true ;;
    [5-9]) python3 -I /usr/local/sbin/nf-hy-settings.py "$a" || true ;;
    esac
done
MENU
cat >"$tmp/settings.py" <<'SETTINGS'
import sys, os, re, json, subprocess, hashlib, tempfile, shutil, fcntl, time, getpass
from pathlib import Path

D=Path('/etc/nf-hysteria')
cfg=D/'server.json'
ver=D/'version'
mode=D/'mode'
ports=D/'ports'
binary=Path('/usr/local/bin/nf-hysteria')
svc='nf-hysteria'
hop='nf-hy-range'
unit=Path('/etc/systemd/system/nf-hysteria.service')
nat=unit.with_name(hop+'.service')
versions={'1':('1.3.5','v1.3.5','41dc8bc3fff6fc1f031666eb294f10b481b80b66229d7c6aca88398d0fba839d'),
          '2':('2.14.1','app/v2.14.1','365d2ad2c8c3c5318930ed85f9ed2c204154af4159da327d44253f66fc200115')}

def run(*args):
    return subprocess.check_output(args,text=True).strip()

def ctl(*args):
    return run('systemctl',*args)

def require(ok,msg):
    if not ok:
        raise ValueError(msg)

def secret(c):
    o=c.get('obfs','')
    return o if isinstance(o,str) else o['salamander']['password']

def build(c,v,key,p):
    if ('tls' in c)!=(v=='2'):
        tls=c['tls'] if 'tls' in c else {k:c[k] for k in ('cert','key')}
        url='http://127.0.0.1:984/'+(D/'auth-key').read_text().strip()
        if v=='1':
            c=dict(tls,up_mbps=1000,down_mbps=1000,auth=dict(mode='external',config=dict(http=url)))
        else:
            c=dict(tls=tls,bandwidth=dict(up='1 gbps',down='1 gbps'),auth=dict(type='http',http=dict(url=url)))
    c['listen']=':'+str(p)
    c.pop('obfs',None)
    if key:
        c['obfs']=key if v=='1' else dict(type='salamander',salamander=dict(password=key))
    return c

def validate(p,a,b,old):
    require(1024<=a<=p<=b<=65535,'Use 1024-65535 and include the listener in the range.')
    reserved={2200,*map(int,run('python3','-I','/usr/local/sbin/nf-ports.py','udp').split())}
    for row in run('ss','-Hlunp').splitlines():
        n=row.split()[3].rsplit(':',1)[-1]
        if n.isdigit() and not (int(n)==old and '"nf-hysteria"' in row):
            reserved.add(int(n))
    busy=sorted(n for n in reserved if a<=n<=b)
    require(not busy,'UDP conflict '+str(busy))

def deploy(src,dst):
    tmp=dst.with_name('.'+dst.name+'.nf-new')
    try:
        run('cp','-aT',src,tmp)
        os.replace(tmp,dst)
    finally:
        tmp.unlink(missing_ok=True)

def start(hopping,p):
    ctl('daemon-reload')
    ctl('restart',svc)
    time.sleep(2)
    ctl('is-active',svc)
    require('"nf-hysteria"' in run('ss','-Hlunp','sport = :'+str(p)),'Listener failed')
    if hopping:
        ctl('enable','--now',hop)
        ctl('is-active',hop)
    else:
        ctl('disable','--now',hop)

def apply(v,c,p,a,b,previous,old,was):
    folder=Path(tempfile.mkdtemp(prefix='nf-hy-change.',dir='/root'))
    print(' Backup',folder)
    changed=[cfg,ver,mode,ports,unit,nat]
    if previous!=v:
        tag,digest=versions[v][1:]
        exe=folder/'download'
        run('curl','-fsSL','--retry','2','--max-time','180','https://github.com/HyNetworks/hysteria/releases/download/'+tag+'/hysteria-linux-amd64','-o',exe)
        require(hashlib.sha256(exe.read_bytes()).hexdigest()==digest,'Checksum failed')
        exe.chmod(0o755)
        changed.append(binary)
    for f in changed:
        if f.exists():
            run('cp','-a',f,folder/f.name)
    rules,count=re.subn(r'--dport \d+:\d+ -m comment --comment nf-hy -j REDIRECT --to-ports \d+',
                         f'--dport {a}:{b} -m comment --comment nf-hy -j REDIRECT --to-ports {p}',nat.read_text())
    require(count==2,'Unexpected range service')
    service=re.sub(r'(?m)^(Standard(?:Output|Error))=.*$',r'\1='+('null' if v=='1' else 'journal'),unit.read_text())
    files={cfg:json.dumps(c),ver:v+'\n',mode:('2\n' if a!=b else '1\n'),ports:f'{a} {b}\n',nat:rules,unit:service}
    try:
        ctl('stop',hop)
        if previous!=v:
            deploy(exe,binary)
        for f,data in files.items():
            tmp=folder/('new-'+f.name)
            if f.exists():
                run('cp','-a',f,tmp)
            tmp.write_text(data)
            deploy(tmp,f)
        start(a!=b,p)
    except BaseException:
        print(' Restoring previous settings...')
        subprocess.run(['systemctl','stop',hop])
        for f in changed:
            saved=folder/f.name
            if saved.exists():
                deploy(saved,f)
            else:
                f.unlink(missing_ok=True)
        start(was,old)
        print(' Previous settings restored.')
        raise
    print('\033[32m Saved. Update clients and router if needed.\033[0m')

def choose(title,items):
    print('\033[33m '+title+'\033[0m')
    for i,name in enumerate(items,1):
        print(f' [\033[36m•{i}\033[0m] {name}')
    print(' [\033[31m•0\033[0m] Back')
    return input(' Select > ').strip()

def main(action):
    initial=ports.read_bytes() if ports.exists() else None
    original=cfg.read_bytes()
    c=json.loads(original)
    previous=v=ver.read_text().strip()
    was=mode.read_text().strip()=='2'
    old=p=int(c['listen'].split(':')[-1])
    a,b=map(int,ports.read_text().split()) if ports.exists() else ((20000,50000) if was else (p,p))
    key=secret(c)
    if action=='status':
        print(' Host',Path('/etc/xray/domain').read_text().strip(),' | Version',versions[v][0])
        print(' UDP',f'{a}-{b} -> {p}' if was else p)
        print(' Obfs', '\033[32mEnabled\033[0m' if key else 'Disabled')
        return
    if action=='5':
        print(' Obfs',key or 'Disabled')
        return
    if action=='6':
        key=getpass.getpass(' New Obfs (empty cancels) > ')
        if not key: return
        require(key.isprintable() and key==getpass.getpass(' Repeat Obfs > '),'Invalid or mismatched input')
    elif action=='7':
        key=''
    elif action=='8':
        v=choose('Hysteria version',['1.3.5','2.14.1'])
        if v not in versions or previous==v: return
        print(' Switching versions resets custom protocol settings. Accounts and Obfs are retained.')
    elif action=='9':
        opt=choose('UDP ports',['Single port','IPv4 hopping range'])
        if opt not in ('1','2'): return
        p=int(input(' Listener port (0 Back) > '))
        if not p: return
        a=b=p
        if opt=='2':
            a,b=map(int,input(' Range e.g. 20000-50000 > ').split('-'))
            require(a<b,'Invalid range')
        print(' UDP',a,b,'->',p)
    else: return
    if choose('Restart Hysteria and disconnect sessions?',['Apply'])!='1': return
    with open('/run/networkfree443.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        require((ports.read_bytes() if ports.exists() else None)==initial and cfg.read_bytes()==original and mode.read_text().strip()==('2' if was else '1') and ver.read_text().strip()==previous,'Settings changed. Retry.')
        if action=='9': validate(p,a,b,old)
        apply(v,build(c,v,key,p),p,a,b,previous,old,was)

if __name__=='__main__':
    os.umask(0o077)
    try:
        main(sys.argv[1])
    except (Exception,KeyboardInterrupt) as e:
        print('\033[31m Error',e,'\033[0m')
        sys.exit(1)

SETTINGS
bash -n "$tmp/hy-menu"
python3 -I -m py_compile "$tmp/settings.py"
python3 -I - "$tmp" <<'PATCH'
from pathlib import Path
import sys
d=Path(sys.argv[1])
s=(d/'nf-ports.py').read_text()
s=s.replace("""            if any(n == 36712 or (hopping and 20000 <= n <= 50000) for n in values):""","""            bounds = Path('/etc/nf-hysteria/ports')
            lo,hi = map(int,bounds.read_text().split()) if bounds.exists() else ((20000,50000) if hopping else (36712,36712))
            if any(lo <= n <= hi for n in values):""")
if 'NF Hysteria conflict' in s and '/etc/nf-hysteria/ports' not in s:
    sys.exit('Unexpected UDP port guard')
(d/'updated.py').write_text(s)
PATCH
python3 -I -m py_compile "$tmp/updated.py"
install_menu(){
    install -m 755 "$tmp/settings.py" /usr/local/sbin/nf-hy-settings.py
    install -m 755 "$tmp/hy-menu" /usr/local/sbin/nf-hy-menu
}
enable_auth(){
    cp -a /usr/bin/usernew /usr/bin/trial "$tmp/"
    mkdir "$tmp/accounts"
    cp "$tmp/usernew" "$tmp/trial" "$tmp/accounts/"
    python3 -I - "$tmp/accounts" <<'ACCOUNTS'
from pathlib import Path
import sys
for name in ('usernew','trial'):
    p=Path(sys.argv[1])/name
    s=p.read_text()
    if 'nf-hy' not in s:
        s=s.replace('read -p "Password : " Pass','read -rsp "Password : " Pass\necho')
        s=s.replace('Pass=1\n','Pass=$(openssl rand -hex 10) || exit 1\n')
        s=s.replace('echo Setting Password: $Pass','')
        s=s.replace('echo -e "$Pass\\n$Pass\\n"|passwd $Login &> /dev/null',"""printf '%s:%s\\n' "$Login" "$Pass" | chpasswd || exit 1
if [[ -f /etc/nf-hysteria/auth-key ]] && getent group nf-hy >/dev/null; then
    usermod -aG nf-hy -- "$Login" || exit 1
fi""")
        for pad in ('   ','    '):
            old='echo -e "Password'+pad+': $Pass"'
            s=s.replace(old+' | tee -a /etc/log-create-ssh.log',old)
            s=s.replace(old,"""printf 'Password    : %s\\n' "$Pass"
if [[ -f /etc/nf-hysteria/auth-key ]] && id -nG "$Login" | tr ' ' '\\n' | grep -qx nf-hy; then
    printf 'HY Auth     : %s:%s\\n' "$Login" "$Pass"
fi""")
    if 'usermod -aG nf-hy' not in s or 'HY Auth' not in s:
        sys.exit('Unrecognized account script '+name)
    p.write_text(s)

ACCOUNTS
    bash -n "$tmp/accounts/usernew"
    bash -n "$tmp/accounts/trial"
    if ! test -x /usr/bin/pamtester; then
        apt-get update
        apt-get install -y --no-remove pamtester
    fi
    getent group nf-hy >/dev/null || groupadd --system nf-hy
    if ! test -s "$D/auth-key"; then openssl rand -hex 32 >"$D/auth-key"; fi
    chmod 600 "$D/auth-key"
    cat >"$tmp/nf-hy-pam.py" <<'HANDLER'
import base64, hmac, json, os, re, socket, subprocess, pwd, grp
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

def verify(obj):
    raw = (base64.b64decode(obj['payload'],validate=True).decode()
           if 'payload' in obj else obj['auth'])
    user, sep, password = raw.partition(':')
    if not sep or not password or not re.fullmatch(r'[a-zA-Z_][a-zA-Z0-9_.-]{0,63}',user):
        return ''
    if any(c in password for c in '\r\n\0') or len(password.encode())>511:
        return ''
    account=pwd.getpwnam(user)
    if not 1000<=account.pw_uid<65534 or user not in grp.getgrnam('nf-hy').gr_mem:
        return ''
    result=subprocess.run(['/usr/bin/pamtester','nf-hy',user,'authenticate','acct_mgmt'],
                          input=(password+'\n').encode(),stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL,timeout=7)
    return user if result.returncode==0 else ''

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass
    def do_POST(self):
        name=''
        try:
            n=int(self.headers.get('Content-Length','0'))
            if 0<n<=4096 and hmac.compare_digest(self.path,self.server.secret):
                name=verify(json.loads(self.rfile.read(n)))
        except Exception:
            pass
        body=json.dumps(dict(ok=bool(name),id=name)).encode()
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(body)))
        self.end_headers()
        self.wfile.write(body)

class Server(HTTPServer):
    def get_request(self):
        sock,addr=super().get_request()
        sock.settimeout(4)
        return sock,addr
    def handle_error(self,*args):
        pass

if __name__=='__main__':
    if os.environ.get('LISTEN_PID')!=str(os.getpid()) or os.environ.get('LISTEN_FDS')!='1':
        raise SystemExit(1)
    server=Server(('127.0.0.1',984),Handler,bind_and_activate=False)
    server.socket.close()
    server.socket=socket.socket(fileno=3)
    server.secret='/'+Path('/etc/nf-hysteria/auth-key').read_text().strip()
    server.serve_forever()

HANDLER
    python3 -I -m py_compile "$tmp/nf-hy-pam.py"
    install -m 700 "$tmp/nf-hy-pam.py" /usr/local/sbin/nf-hy-pam.py
    cat >/etc/pam.d/nf-hy <<'PAM'
auth requisite pam_succeed_if.so quiet uid >= 1000
auth requisite pam_succeed_if.so quiet user ingroup nf-hy
auth required pam_unix.so
account required pam_unix.so
PAM
    cat >/etc/systemd/system/nf-hy-auth.socket <<'SOCK'
[Unit]
Description=NETWORKFREE local Hysteria authentication socket
[Socket]
ListenStream=127.0.0.1:984
[Install]
WantedBy=sockets.target
SOCK
    cat >/etc/systemd/system/nf-hy-auth.service <<'SERVER'
[Unit]
Description=NETWORKFREE Hysteria PAM
Requires=nf-hy-auth.socket
After=nf-hy-auth.socket
[Service]
ExecStart=/usr/bin/python3 -I /usr/local/sbin/nf-hy-pam.py
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
NoNewPrivileges=true
LimitCORE=0
Restart=on-failure
SERVER
    install -d /etc/systemd/system/nf-hysteria.service.d
    printf '[Unit]\nRequires=nf-hy-auth.socket\nAfter=nf-hy-auth.socket\n' >/etc/systemd/system/nf-hysteria.service.d/auth.conf
    chmod 644 /etc/systemd/system/nf-hy-auth.{socket,service} /etc/systemd/system/nf-hysteria.service.d/auth.conf
    systemctl daemon-reload
    systemctl enable --now nf-hy-auth.socket
    systemctl restart nf-hy-auth.service
    python3 -I - <<'PROBE'
import json,urllib.request
from pathlib import Path
url='http://127.0.0.1:984/'+Path('/etc/nf-hysteria/auth-key').read_text().strip()
with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url,b'{}',timeout=5) as reply:
    if json.load(reply).get('ok') is not False: raise SystemExit('Authentication check failed')
PROBE
    install -m 755 "$tmp/accounts/usernew" /usr/bin/usernew
    install -m 755 "$tmp/accounts/trial" /usr/bin/trial
}
if [[ ${1:-} == --menu-only && ! -s $D/auth-key ]]; then echo 'Use --ssh-auth to migrate token accounts first'; exit 1; fi
if [[ ${1:-} == --ssh-auth ]]; then
    test -s "$D/server.json"
    test -s "$D/version"
    grep -q 'NF Hysteria conflict' "$tmp/updated.py"
    cp -a /usr/local/sbin/nf-hy-menu "$tmp/"
    enable_auth
    python3 -I - "$tmp" <<'MIGRATE'
import json,sys
from pathlib import Path
d=Path('/etc/nf-hysteria')
c=json.loads((d/'server.json').read_text())
url='http://127.0.0.1:984/'+(d/'auth-key').read_text().strip()
v=(d/'version').read_text().strip()
if v not in ('1','2'): raise SystemExit('Invalid version')
c['auth']=dict(mode='external',config=dict(http=url)) if v=='1' else dict(type='http',http=dict(url=url))
(Path(sys.argv[1])/'server.json').write_text(json.dumps(c))
MIGRATE
    install -m 640 -g nfhy "$tmp/server.json" "$D/server.json"
    if ! systemctl restart nf-hysteria || ! sleep 2 || ! systemctl is-active --quiet nf-hysteria; then
        cp -a "$tmp/nf-hysteria/server.json" "$D/server.json"
        systemctl restart nf-hysteria
        echo 'Restored previous server.json'
        exit 1
    fi
    install -m 755 "$tmp/updated.py" "$P"
    install_menu
    echo 'SSH authentication enabled. Authorize existing users in menu 17 > 1.'
    exit 0
fi
if [[ ${1:-} == --menu-only ]]; then
    test -s "$D/server.json"
    grep -q 'NF Hysteria conflict' "$tmp/updated.py"
    cp -a /usr/local/sbin/nf-hy-menu "$tmp/"
    if [[ -f /usr/local/sbin/nf-hy-settings.py ]]; then cp -a /usr/local/sbin/nf-hy-settings.py "$tmp/"; fi
    python3 -I "$tmp/settings.py" status
    install -m 755 "$tmp/updated.py" "$P"
    install_menu
    echo 'Menu 17 updated'
    exit 0
fi
printf '\033[100;33m    NF UDP HYSTERIA    \033[0m\n [\033[36m•1\033[0m] Hysteria 1.3.5\n [\033[36m•2\033[0m] Hysteria 2.14.1\n [\033[31m•0\033[0m] Back\n'
read -rp ' Select > ' v
case $v in
1) tag=v1.3.5; sum=41dc8bc3fff6fc1f031666eb294f10b481b80b66229d7c6aca88398d0fba839d ;;
2) tag=app/v2.14.1; sum=365d2ad2c8c3c5318930ed85f9ed2c204154af4159da327d44253f66fc200115 ;;
0) exit 0 ;;
*) exit 1 ;;
esac
printf ' [\033[36m•1\033[0m] UDP 36712 only\n [\033[36m•2\033[0m] UDP 20000-50000 (IPv4)\n [\033[31m•0\033[0m] Back\n'
read -rp ' Select > ' mode
[[ $mode != 0 ]] || exit 0
[[ $mode == 1 || $mode == 2 ]]
wan=$(ip -4 route get 1.1.1.1 | awk '/dev/{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1);exit}}')
[[ $wan =~ ^[a-zA-Z0-9_.-]+$ ]]
udp_ports=$(python3 -I "$P" udp)
[[ -n $udp_ports ]]
for n in $udp_ports; do
    if ((n==36712 || (mode==2 && n>=20000 && n<=50000))); then echo "OpenVPN UDP conflict $n"; exit 1; fi
done
if [[ -n $(ss -Hlun 'sport = :36712') ]] && ! systemctl is-active --quiet nf-hysteria; then echo 'UDP 36712 occupied'; exit 1; fi
if [[ $mode == 2 ]]; then
    ss -Hlun | awk '$4 !~ /^(127\.|\[::1\])/ {n=split($4,a,":");p=a[n]+0;if(p>=20000 && p<=50000 && p!=36712){print "UDP conflict",p;err=1}} END{exit err}'
fi
read -rsp ' Optional obfs (Enter for none) > ' obfs
echo
curl -fsSL --retry 2 "https://github.com/HyNetworks/hysteria/releases/download/$tag/hysteria-linux-amd64" -o "$tmp/hy"
echo "$sum  $tmp/hy" | sha256sum -c -
python3 -I - "$tmp" <<'PY'
from pathlib import Path
import sys
d=Path(sys.argv[1])
p=d/'m-sshovpn'
s=p.read_text()
if '•17' not in s:
    i=s.index('echo -e " [\\e[31m•0')
    s=s[:i]+'echo -e " [\\e[36m•17\\e[0m] UDP Hysteria"\n'+s[i:]
    s=s.replace('case $opt in','case $opt in\n17) /usr/local/sbin/nf-hy-menu; exec bash /usr/bin/m-sshovpn ;;',1)
assert '17) /usr/local/sbin/nf-hy-menu' in s
(d/'menu').write_text(s)
s=(d/'updated.py').read_text()
if 'NF Hysteria conflict' not in s:
    i=s.index('        values=d[i]')+len('        values=d[i]')
    s=s[:i]+"""
        if proto == 'udp' and os.path.isfile('/etc/nf-hysteria/mode'):
            with open('/etc/nf-hysteria/mode') as f:
                hopping = f.read().strip() == '2'
            bounds = Path('/etc/nf-hysteria/ports')
            lo,hi = map(int,bounds.read_text().split()) if bounds.exists() else ((20000,50000) if hopping else (36712,36712))
            if any(lo <= n <= hi for n in values):
                raise ValueError('NF Hysteria conflict')"""+s[i:]
(d/'ports.py').write_text(s)
PY
bash -n "$tmp/menu"
python3 -I -m py_compile "$tmp/ports.py"
if id nfhy >/dev/null 2>&1; then
    [[ -f $D/version && $(id -u nfhy) != 0 ]] || exit 1
else useradd --system --user-group --no-create-home --shell /usr/sbin/nologin nfhy; fi
install -d -m 750 -g nfhy "$D" "$D/users"
install -m 755 "$tmp/hy" /usr/local/bin/nf-hysteria
enable_auth
install_menu
rm -f "$D/ports"
printf '%s\n' "$mode" >"$D/mode"
printf '%s\n' "$v" >"$D/version"
OBFS="$obfs" python3 -I - "$v" >"$D/server.json" <<'CONFIG'
import os,sys,json
base='/etc/nf-hysteria/'
tls=dict(cert=base+'crt',key=base+'key')
url='http://127.0.0.1:984/'+open(base+'auth-key').read().strip()
o=os.environ['OBFS']
c=dict(listen=':36712')
if sys.argv[1]=='1':
    c.update(tls,up_mbps=1000,down_mbps=1000,auth=dict(mode='external',config=dict(http=url)))
    if o: c.update(obfs=o)
else:
    c.update(tls=tls,auth=dict(type='http',http=dict(url=url)),bandwidth=dict(up='1 gbps',down='1 gbps'))
    if o: c.update(obfs=dict(type='salamander',salamander=dict(password=o)))
json.dump(c,sys.stdout)
CONFIG
unset obfs
chown root:nfhy "$D/server.json"
chmod 640 "$D/server.json"
cat >/etc/systemd/system/nf-hysteria.service <<'UNIT'
[Unit]
Description=NETWORKFREE Hysteria
After=network-online.target nf-public-ports.service
Wants=network-online.target
[Service]
User=nfhy
Group=nfhy
ExecStartPre=+/usr/bin/install -g nfhy -m 640 /etc/xray/xray.crt /etc/nf-hysteria/crt
ExecStartPre=+/usr/bin/install -g nfhy -m 640 /etc/xray/xray.key /etc/nf-hysteria/key
ExecStart=/usr/local/bin/nf-hysteria server -c /etc/nf-hysteria/server.json
StandardOutput=journal
StandardError=journal
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectHome=true
PrivateTmp=true
ProtectSystem=full
[Install]
WantedBy=multi-user.target
UNIT
if [[ $v == 1 ]]; then sed -i "s/StandardOutput=journal/StandardOutput=null/;s/StandardError=journal/StandardError=null/" /etc/systemd/system/nf-hysteria.service; fi
chmod 644 /etc/systemd/system/nf-hysteria.service
install -d /etc/letsencrypt/renewal-hooks/deploy
cat >/etc/letsencrypt/renewal-hooks/deploy/zz-nf-hysteria <<'HOOK'
#!/bin/bash
systemctl try-restart nf-hysteria.service
HOOK
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/zz-nf-hysteria
if systemctl is-active --quiet nf-hy-range; then systemctl stop nf-hy-range; fi
cat >/etc/systemd/system/nf-hy-range.service <<UNIT
[Unit]
Description=NETWORKFREE Hysteria IPv4 UDP range
After=network-online.target netfilter-persistent.service nf-hysteria.service
Requires=nf-hysteria.service
PartOf=nf-hysteria.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/iptables -w -t nat -A PREROUTING -i $wan -m addrtype --dst-type LOCAL -p udp --dport 20000:50000 -m comment --comment nf-hy -j REDIRECT --to-ports 36712
ExecStop=/usr/sbin/iptables -w -t nat -D PREROUTING -i $wan -m addrtype --dst-type LOCAL -p udp --dport 20000:50000 -m comment --comment nf-hy -j REDIRECT --to-ports 36712
[Install]
WantedBy=multi-user.target
UNIT
chmod 644 /etc/systemd/system/nf-hy-range.service
systemctl daemon-reload
systemctl enable nf-hysteria
systemctl restart nf-hysteria
sleep 2
systemctl is-active nf-hysteria
ss -Hlun 'sport = :36712' | grep 36712
install -m 755 "$tmp/ports.py" "$P"
install -m 755 "$tmp/menu" /usr/bin/m-sshovpn
if [[ $mode == 2 ]]; then systemctl enable --now nf-hy-range; else systemctl disable nf-hy-range; fi
echo "Ready. SSH menu 17. Backup $tmp"
