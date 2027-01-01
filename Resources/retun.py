import sys, time, subprocess
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import gate as g
c = g.api('configs')
r = g.rules()
g.check(g.ours(r) and c['mode'] == 'rule' and all((not row['extra']['disabled'] for row in r)))
g.check(c['ipv6'] and c['tun']['enable'] and (not c['tun'].get('inet6-address')))
src = g.cfg.read_text()
g.check('\nmode: global\n' in src and src.count('\nrules:\n') == 1 and ('\nfind-process-mode:' not in src) and ('\nipv6: true\n' in src))
selected = g.api('proxies/GLOBAL')['now']
g.check(selected not in ('REJECT', 'DIRECT'))
src = src.replace('\nmode: global\n', '\nmode: rule\n').replace('\nrules:\n', "\nfind-process-mode: always\nrules:\n- 'PROCESS-PATH-REGEX," + g.pattern + ",REJECT'\n- MATCH,GLOBAL\n")
g.api('configs?force=false', 'PUT', {'payload': src})
g.check(g.ours(g.rules()))
if g.api('proxies/GLOBAL')['now'] != selected:
    g.api('proxies/GLOBAL', 'PUT', {'name': selected})
time.sleep(2)
print(g.api('configs')['tun'].get('inet6-address'))
