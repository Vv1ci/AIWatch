import json, subprocess, os, sys, re, uuid
from pathlib import Path
sock = '/var/run/clash-verge-service/users/%d/verge-mihomo.sock' % os.getuid()
cfg = Path.home() / 'Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml'
settings = json.loads(Path(__file__).with_name('settings.json').read_text())
home_pattern = ''.join((ch if ch.isascii() and (ch.isalnum() or ch in '/_-') else '\\x%02x' % ord(ch) if ord(ch) < 128 else ch for ch in str(Path.home())))
pattern = '^(' + home_pattern + ')?/Applications/(Gemini|Claude)[.]app/Contents/'

def api(ep, method='GET', payload=None):
    a = ['/usr/bin/curl', '-qfs', '--max-time', '2', '--noproxy', '*', '--unix-socket', sock, 'http://localhost/' + ep, '-X', method]
    if payload is not None:
        a += ['-H', 'Content-Type: application/json', '--data-binary', '@-']
    return json.loads(subprocess.check_output(a, input=json.dumps(payload).encode() if payload is not None else None) or b'{}')

def rules():
    return api('rules')['rules'][:2]

def ours(r):
    return len(r) == 2 and r[0]['type'] == 'ProcessPathRegex' and (r[0]['payload'] == pattern) and (r[0]['proxy'] == 'REJECT') and (r[1]['type'] == 'Match') and (r[1]['proxy'] == 'GLOBAL')

def check(cond):
    if not cond:
        raise ValueError('incompatible')

def install():
    c = api('configs')
    check(c['mode'] == 'global' and c['tun']['enable'] and (c['mixed-port'] == settings['mixedPort']))
    if ours(rules()):
        return
    src = cfg.read_text()
    check('\nmode: global\n' in src and src.count('\nrules:\n') == 1 and ('\nfind-process-mode:' not in src))
    selected = api('proxies/GLOBAL')['now']
    check(selected not in ('REJECT', 'DIRECT'))
    src = src.replace('\nrules:\n', "\nfind-process-mode: always\nrules:\n- 'PROCESS-PATH-REGEX," + pattern + ",REJECT'\n- MATCH,GLOBAL\n")
    api('configs?force=false', 'PUT', {'payload': src})
    check(ours(rules()))
    if api('proxies/GLOBAL')['now'] != selected:
        api('proxies/GLOBAL', 'PUT', {'name': selected})
    check(api('proxies/GLOBAL')['now'] == selected)
    api('rules/disable', 'PATCH', {'0': True, '1': True})

def owned_sockets():
    out = {}
    for pid in sys.argv[2:]:
        if not pid.isdigit():
            continue
        p = subprocess.run(['/bin/ps', '-p', pid, '-o', 'comm='], capture_output=True, text=True)
        if not re.match(pattern, p.stdout.strip()):
            continue
        out[pid] = True
    if not out:
        return set()
    p = subprocess.run(['/usr/sbin/lsof', '-nP', '-a', '-p', ','.join(out), '-i', '-F', 'Pn'], capture_output=True, text=True, timeout=2)
    check(p.returncode in (0, 1))
    endpoints = set()
    proto = ''
    for line in p.stdout.splitlines():
        if line.startswith('P'):
            proto = line[1:].lower()
        if line.startswith('n') and '->' in line:
            (local, remote) = line[1:].split('->', 1)
            if ':' in local and ':' in remote:
                (addr, port) = local.rsplit(':', 1)
                endpoints.add((proto, addr.strip('[]'), port, remote.rsplit(':', 1)[1]))
    return endpoints

def drain():
    old = None
    for item in api('connections')['connections'] or []:
        m = item['metadata']
        path = m.get('processPath', '')
        if path and (not re.match(pattern, path)):
            continue
        if not path:
            if old is None:
                old = owned_sockets()
            if (m['network'], m['sourceIP'], str(m['sourcePort']), str(m['destinationPort'])) not in old:
                continue
        api('connections/' + str(uuid.UUID(item['id'])), 'DELETE')

def gate(block):
    c = api('configs')
    r = rules()
    if not ours(r):
        if not block:
            return 'plain'
        check(c['mode'] == 'global')
        install()
        c = api('configs')
        r = rules()
    check(ours(r))
    enabled = all((not v['extra']['disabled'] for v in r))
    if block:
        check(c['tun']['enable'] and c['mode'] in ('global', 'rule'))
        if c['mode'] == 'rule' and (not enabled):
            raise ValueError('mode')
        if not enabled:
            api('rules/disable', 'PATCH', {'0': False, '1': False})
        if c['mode'] == 'global':
            api('configs', 'PATCH', {'mode': 'rule', 'find-process-mode': 'always'})
        c = api('configs')
        r = rules()
        check(c['mode'] == 'rule' and c['tun']['enable'] and ours(r) and all((not v['extra']['disabled'] for v in r)))
        drain()
        return 'blocked'
    if enabled and c['mode'] == 'rule':
        api('configs', 'PATCH', {'mode': 'global'})
        check(api('configs')['mode'] == 'global')
    if enabled:
        api('rules/disable', 'PATCH', {'0': True, '1': True})
    return 'open'
if __name__ == '__main__':
    try:
        cmd = sys.argv[1]
        if cmd == 'install':
            install()
            print('installed')
        elif cmd in ('block', 'open'):
            print(gate(cmd == 'block'))
        elif cmd == 'status':
            c = api('configs')
            r = rules()
            print(c['mode'], ours(r), [v['extra']['disabled'] for v in r], c.get('find-process-mode'), c['tun']['enable'])
    except Exception as e:
        print('error', type(e).__name__)
        sys.exit(1)
