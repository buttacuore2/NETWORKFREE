"""Manage NETWORKFREE shared TCP listeners, Ubuntu 20.04."""
import fcntl, hashlib, json, os, re, shutil, subprocess, sys, tempfile, time
from pathlib import Path

base = Path('/etc/nginx')
site = base/'conf.d/xray.conf'
stream = base/'networkfree-443.stream'
state = Path('/var/backups/networkfree443/current.json')
public = Path('/var/lib/nf31-public')
mobile = Path('/root/nf-profiles/mobile')
defaults = [[80,8080,8880],[443]]
protected = {22,53,69,81,109,143,222,700,701,702,777,1194,2096,2200,12443,14443,18443}
acme = '# NF certificate only\n'
bind = re.compile(r'(?m)^[ \t]*listen[ \t]+(\[::\]:)?([0-9]+)[ \t]*(?:ipv6only=on)?[ \t]*;[^\n]*\n')

def ports():
    return json.loads(state.read_text()).get('shared_ports',defaults)

def replace(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as tmp:
        tmp.write(data)
        os.fchmod(tmp.fileno(),path.stat().st_mode & 0o777)
    os.replace(tmp.name,path)

def render(src, old, new, secure):
    if not secure:
        src = src.split(acme)[0]
    matches = list(bind.finditer(src))
    v6 = any(m[1] for m in matches)
    for family in ([False,True] if v6 else [False]):
        if sorted(int(m[2]) for m in matches if bool(m[1]) == family) != sorted(old):
            raise ValueError('Unexpected listeners. Inspect nginx configuration.')
    def lines(port):
        s = '    listen %d;\n' % port
        if v6:
            s += '    listen [::]:%d%s;\n' % (port,' ipv6only=on' if secure else '')
        return s
    i = matches[0].start()
    result = src[:i] + ''.join(map(lines,new)) + bind.sub('',src[i:])
    if not secure and 80 not in new:
        result += acme + 'server {\n' + lines(80) + '''    server_name _;
    location ^~ /.well-known/acme-challenge/ { root /var/lib/networkfree443/acme; }
    location / { return 404; }
}
'''
    return result

def sockets():
    result = {}
    for row in subprocess.check_output(['ss','-Hlnpt'],text=True).splitlines():
        port = row.split()[3].rsplit(':',1)[-1]
        if port.isdigit():
            result.setdefault(int(port),[]).append(row)
    return result

def change(old, new):
    flat = new[0]+new[1]
    if not all(new) or len(set(flat)) != len(flat):
        raise ValueError('Keep one or more unique ports per group.')
    if 80 in new[1] or 443 in new[0]:
        raise ValueError('80 is reserved for HTTP and 443 for TLS.')
    if any(not 1 <= n <= 65535 or n in protected for n in flat):
        raise ValueError('Invalid or reserved port.')
    with open('/run/networkfree443.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        info=json.loads(state.read_text())
        if info['phase']!='active' or ports()!=old:
            raise ValueError('Configuration changed. Reopen menu.')
        if set(flat)&set(direct()[0]):
            raise ValueError("OpenVPN TCP port reserved")
        before=set(sum(old,[]))|{80}
        wanted=set(flat)|{80}
        busy=(wanted-before)&sockets().keys()
        if busy:
            raise ValueError('TCP already occupied: '+str(sorted(busy)))
        files={}
        for idx,path in enumerate((site,stream)):
            if path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest()!=info['hashes'][str(path)]:
                raise ValueError('Unexpected edits to '+str(path))
            files[path]=render(path.read_text(),old[idx],new[idx],idx==1).encode()
            info['hashes'][str(path)]=hashlib.sha256(files[path]).hexdigest()
        for name,port in [('ws',new[0][0]),('wss',new[1][0]),('tls',new[1][0])]:
            for folder in (mobile,public):
                path=folder/(name+'.ovpn')
                if path.is_symlink():
                    raise ValueError('Unexpected profile link')
                data,count=re.subn(r'(?m)^(remote \S+ )\d+$',lambda m:m[1]+str(port),path.read_text())
                if count!=1:
                    raise ValueError('Unexpected profile '+str(path))
                if name=='tls':
                    data=re.sub(r'(?m)^(# tls .*:)\d+$',lambda m:m[1]+str(port),data)
                files[path]=data.encode()
        info['shared_ports']=new
        files[state]=json.dumps(info,indent=2).encode()
        backup=Path(tempfile.mkdtemp(dir=state.parent,prefix='ports-'))
        print('Backup',backup,flush=True)
        for path in files:
            dest=backup/str(path).lstrip('/')
            dest.parent.mkdir(parents=True,exist_ok=True)
            shutil.copy2(path,dest)
        try:
            for path in (site,stream):
                replace(path,files[path])
            subprocess.run(['nginx','-t'],check=True)
            subprocess.run(['systemctl','reload','nginx'],check=True)
            for _ in range(50):
                time.sleep(.1)
                active=sockets()
                if all(active.get(n) and all('"nginx"' in r for r in active[n]) for n in wanted) and not (before-wanted)&active.keys():
                    break
            else:
                raise RuntimeError('Listener change failed')
            for path in files:
                if path not in (site,stream):
                    replace(path,files[path])
        except BaseException:
            for path in files:
                shutil.copy2(backup/str(path).lstrip('/'),path)
            subprocess.run(['systemctl','reload','nginx'],check=True)
            raise
        print('Saved. Update router, firewall and clients where necessary.')

direct_file=Path('/etc/openvpn/nf3/public-ports.json')
def direct():
    return json.loads(direct_file.read_text()) if direct_file.exists() else [[1194],[2200]]

def validate_direct(d,http):
    for i,(proto,default) in enumerate((('tcp',1194),('udp',2200))):
        values=d[i]
        if proto == 'udp' and os.path.isfile('/etc/nf-hysteria/mode'):
            with open('/etc/nf-hysteria/mode') as f:
                hopping = f.read().strip() == '2'
            bounds = Path('/etc/nf-hysteria/ports')
            lo,hi = map(int,bounds.read_text().split()) if bounds.exists() else ((20000,50000) if hopping else (36712,36712))
            if any(lo <= n <= hi for n in values):
                raise ValueError('NF Hysteria conflict')
        if not values or len(values)!=len(set(values)):
            raise ValueError('Keep at least one unique port per protocol')
        if any(type(n)!=int or not 1<=n<=65535 or (n in protected and n!=default) for n in values):
            raise ValueError('Invalid or protected port')
        if not i and set(values)&(set(http[0]+http[1])|{80,443}):
            raise ValueError('Shared TCP port already reserved')
        for row in subprocess.check_output(['ss','-Hln'+proto[0]],text=True).splitlines():
            n=row.split()[3].rsplit(':',1)[-1]
            if n.isdigit() and int(n) in values and int(n)!=default:
                raise ValueError('Port occupied: '+proto+' '+n)

def rules(d):
    # IPv4 local destinations only. Preserve source IP and loopback.
    for table,chain in [('mangle','NF32_PUBLIC_BLOCK'),('nat','NF32_PUBLIC_NAT')]:
        cmd=['iptables','-w','5','-t',table]
        def exists(*args):
            return subprocess.run(cmd+list(args),stderr=subprocess.DEVNULL).returncode==0
        jump=['!','-i','lo','-m','addrtype','--dst-type','LOCAL','-j',chain]
        if not exists('-S',chain):
            subprocess.run(cmd+['-N',chain],check=True)
        lines=['*'+table,'-F '+chain]
        for i,(proto,default) in enumerate((('tcp',1194),('udp',2200))):
            prefix='-A %s -p %s --dport ' % (chain,proto)
            if table=='mangle':
                if default not in d[i]:
                    lines.append(prefix+str(default)+' -j DROP')
            else:
                for n in d[i]:
                    if n!=default:
                        lines.append(prefix+str(n)+' -j REDIRECT --to-ports '+str(default))
        lines.append('COMMIT')
        subprocess.run(['iptables-restore','-w','5','--noflush'],input='\n'.join(lines)+'\n',text=True,check=True)
        if not exists('-C','PREROUTING',*jump):
            subprocess.run(cmd+['-I','PREROUTING','1']+jump,check=True)

def change_direct(old,new):
    with open('/run/networkfree443.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        if old!=ports()+direct():
            raise ValueError('Settings changed. Reopen menu.')
        validate_direct(new[2:],new[:2])
        backup=Path(tempfile.mkdtemp(dir=state.parent,prefix='direct-'))
        print('Backup',backup)
        if not direct_file.exists():
            direct_file.write_text(json.dumps(old[2:]))
        files={direct_file:json.dumps(new[2:]).encode()}
        for name,values in zip(('tcp','udp'),new[2:]):
            for folder in (mobile,public,mobile.parent):
                p=folder/(name+'.ovpn')
                if p.is_symlink():
                    raise ValueError('Unexpected profile link')
                data,count=re.subn(r'(?m)^(remote \S+ )\d+$',lambda m:m[1]+str(values[0]),p.read_text())
                if count!=1:
                    raise ValueError('Unexpected profile '+str(p))
                files[p]=data.encode()
        for p in files:
            dest=backup/str(p).lstrip('/')
            dest.parent.mkdir(parents=True,exist_ok=True)
            shutil.copy2(p,dest)
        try:
            rules(new[2:])
            for p,data in files.items():
                replace(p,data)
        except BaseException:
            for p in files:
                shutil.copy2(backup/str(p).lstrip('/'),p)
            rules(old[2:])
            raise
        print('Saved IPv4 forwarding. Update router and client ports.')

GROUPS = ('WS / HTTP', 'TLS / WSS / gRPC', 'OpenVPN TCP', 'OpenVPN UDP')
ACTIONS = ('Add port', 'Replace port', 'Remove port', 'Set default port')
COLOR = sys.stdout.isatty() and os.getenv('TERM') != 'dumb' and 'NO_COLOR' not in os.environ


def ink(value, code):
    return f'\033[{code}m{value}\033[0m' if COLOR else str(value)


def header(title):
    if COLOR:
        print('\033[2J\033[H', end='')
    rule = ink('━' * 46, '33')
    print(rule)
    print(ink(('• ' + title + ' •').center(46), '1;33;100'))
    print(rule)


def show_ports(groups):
    print(ink(' CURRENT PORTS', '1;33'))
    for label, values in zip(GROUPS, groups):
        extra = ''.join(', ' + str(n) for n in values[1:])
        print(' ' + label.ljust(19) + ink(values[0], '1;32') + extra)
    print(ink(' First port = default for downloads', '32'))
    print(' Port 80 stays available for ACME.')


def choose(title, options, back='Back'):
    print(ink('\n ' + title, '1;33'))
    for number, label in enumerate(options, 1):
        print(' [' + ink('•' + str(number), '1;36') + '] ' + label)
    print(' [' + ink('•0', '1;31') + '] ' + back)
    print(ink('━' * 46, '33'))
    while True:
        value = input(ink(' Select > ', '1;36')).strip()
        if value in ('', '0'):
            return 0
        if value in map(str, range(1, len(options)+1)):
            return int(value)
        print(ink(' Choose a number from the list.', '31'))


def menu():
    while True:
        old = ports() + direct()
        header('NF PORT MANAGER')
        show_ports(old)
        action = choose('PORT SETTINGS', ACTIONS)
        if not action:
            return
        title = ACTIONS[action-1].upper()
        header(title)
        group = choose('SELECT PROTOCOL', GROUPS)
        if not group:
            continue
        new = [row[:] for row in old]
        values = new[group-1]
        header(GROUPS[group-1])
        print(' Current ports   ' + ', '.join(map(str, values)))
        try:
            if action != 1:
                index = choose(title, [str(p) + (' (default)' if i == 0 else '')
                                       for i,p in enumerate(values)])
                if not index:
                    continue
                index -= 1
            if action in (1, 2):
                raw = input(ink(' New port (0 = Back) > ', '1;36')).strip()
                if raw in ('', '0'):
                    continue
                if not raw.isdigit() or not 1 <= int(raw) <= 65535:
                    raise ValueError('Enter a port between 1 and 65535.')
                if action == 1:
                    values.append(int(raw))
                else:
                    values[index] = int(raw)
            elif action == 3:
                if len(values) == 1:
                    raise ValueError('Keep at least one port.')
                values.pop(index)
            else:
                values.insert(0, values.pop(index))
            if old == new:
                continue
            header('REVIEW CHANGES')
            print(ink(' ' + GROUPS[group-1], '1;33'))
            print(' Before   ' + ', '.join(map(str, old[group-1])))
            print(' After    ' + ink(', '.join(map(str, values)), '1;32'))
            if not choose('CONFIRM', ['Save changes'], 'Cancel'):
                continue
            if group in (3, 4):
                change_direct(old, new)
            else:
                change(old[:2], new[:2])
            print(ink(' Changes saved.', '1;32'))
        except (ValueError, OSError, RuntimeError, subprocess.CalledProcessError) as e:
            print(ink(' Error: ' + str(e), '1;31'))
        input(' Press Enter to return ')


if __name__=='__main__':
    if sys.argv[1:]==['--restore']:
        if direct_file.exists():
            with open('/run/networkfree443.lock','a') as lock:
                fcntl.flock(lock,fcntl.LOCK_EX)
                d=direct()
                validate_direct(d,ports())
                rules(d)
    elif len(sys.argv)>1:
        print(' '.join(map(str,(ports()+direct())[{'ws':0,'tls':1,'tcp':2,'udp':3}[sys.argv[1]]])))
    else:
        menu()

