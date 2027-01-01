"""Minimal, local-only Mihomo simulation. No real config, addresses or credentials."""
import json
import socketserver
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path

root = Path(sys.argv[1])
file = root / 'Library/Application Support/mihomo-party/work/default/config.yaml'
file.parent.mkdir(parents=True)
file.write_text(f'external-controller-unix: {root}/fixture.sock\nmixed-port: 19081\nmode: global\nfind-process-mode: strict\nrules:\n  - MATCH,DIRECT\n')
config = {'mode': 'global', 'tun': {'enable': True, 'inet4-address': ['192.0.2.1/30']}, 'mixed-port': 19081}
rules = []
finished = False
target = '00000000-0000-4000-8000-000000000001'
deleted = []


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle_api(self):
        global finished
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))) or b'{}')
        response = {}
        if self.path == '/configs':
            config.update(body)
            response = config
        elif self.path == '/rules':
            response = {'rules': rules}
        elif self.path == '/proxies/GLOBAL':
            response = {'now': 'example'}
        elif self.path == '/configs?force=false':
            text = body['payload']
            assert 'mode: rule' in text
            config['mode'] = 'rule'
            pattern = text.split('PROCESS-PATH-REGEX,')[1].split(',REJECT')[0]
            rules.extend([dict(type='ProcessPathRegex', payload=pattern, proxy='REJECT'),
                          dict(type='Match', proxy='GLOBAL')])
            for rule in rules:
                rule['extra'] = {'disabled': False}
        elif self.path == '/connections':
            response = {'connections': [
                {'id': target, 'metadata': {'processPath': '/Applications/Gemini.app/Contents/MacOS/Gemini'}},
                {'id': target[:-1]+'2', 'metadata': {'processPath': '/Applications/Browser.app/Contents/MacOS/Browser'}}]}
        elif self.path == '/connections/'+target:
            assert self.command == 'DELETE'
            deleted.append(target)
        elif self.path == '/rules/disable':
            assert config['mode'] == 'global' and deleted == [target]
            for i, rule in enumerate(rules):
                rule['extra']['disabled'] = body[str(i)]
        else:
            raise ValueError(self.path)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(response).encode())
        if self.path == '/rules' and rules and all(r['extra']['disabled'] for r in rules):
            finished = True

    do_GET = do_PATCH = do_PUT = do_DELETE = handle_api


with socketserver.UnixStreamServer(str(root/'fixture.sock'), Handler) as server:
    server.timeout = 5
    while not finished:
        server.handle_request()
