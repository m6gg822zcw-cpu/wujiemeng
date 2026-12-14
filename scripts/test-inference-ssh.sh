#!/bin/bash
# Run only on the ephemeral macOS CI runner. Private keys live in runner temp.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
fixture=Tests/InferenceCI.json
cleanup() {
  test -z "${node_pid:-}" || kill "$node_pid" 2>/dev/null || true
  test ! -f "$dir/sshd.pid" || sudo kill "$(cat "$dir/sshd.pid")" 2>/dev/null || true
  test -z "${http_pid:-}" || kill "$http_pid" 2>/dev/null || true
  echo '{}' > "$fixture"
  rm -rf "$dir"
}
trap cleanup EXIT
ssh-keygen -q -t ed25519 -N '' -f "$dir/device"
ssh-keygen -q -t ed25519 -N '' -f "$dir/host"
python3 - "$dir" "$fixture" <<'PY'
import base64, hashlib, json, pathlib, struct, sys
d=pathlib.Path(sys.argv[1])
data=base64.b64decode(''.join((d/'device').read_text().splitlines()[1:-1]))
assert data.startswith(b'openssh-key-v1\0')
def field(data, off):
    n,=struct.unpack_from('>I',data,off)
    return data[off+4:off+4+n], off+4+n
pos=15
for _ in range(3): _,pos=field(data,pos)
pos+=4
_,pos=field(data,pos)
payload,_=field(data,pos)
kind,pos=field(payload,8)
assert kind==b'ssh-ed25519'
pub,pos=field(payload,pos)
private,pos=field(payload,pos)
assert len(private)==64 and pub==private[32:]
fingerprint=base64.b64encode(hashlib.sha256(base64.b64decode((d/'host.pub').read_text().split()[1])).digest()).decode().rstrip('=')
import getpass
pathlib.Path(sys.argv[2]).write_text(json.dumps(dict(seed=base64.b64encode(private[:32]).decode(), user=getpass.getuser(), pin='SHA256:'+fingerprint)))
PY
cat > "$dir/sshd_config" <<EOF
Port 18222
ListenAddress 127.0.0.1
HostKey $dir/host
PidFile $dir/sshd.pid
AuthorizedKeysFile $dir/device.pub
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
AllowUsers $(id -un)
AllowTcpForwarding local
PermitOpen 127.0.0.1:8765 127.0.0.1:18766
MaxSessions 0
EOF
sudo /usr/sbin/sshd -f "$dir/sshd_config" -E "$dir/sshd.log"
python3 -u server/research-node/relay.py &
node_pid=$!
python3 -u - "$dir" <<'PY' &
from http.server import BaseHTTPRequestHandler,HTTPServer
import json,sys
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
sys.path.insert(0,str(Path('server').resolve()))
from learning import Memory, Problem
mem=Memory(Path(sys.argv[1]))
class Handler(BaseHTTPRequestHandler):
    def send(self, code, obj):
        b=json.dumps(obj).encode();self.send_response(code);self.send_header('Content-Length', str(len(b)));self.end_headers();self.wfile.write(b)
    def do_GET(self):
        if self.path.startswith('/api/learning/'):
            if self.headers.get('Authorization') != 'Bearer session-test':return self.send(401,{})
            if self.path.startswith('/api/learning/stats?'):
                return self.send(200,mem.stats(parse_qs(urlsplit(self.path).query)['target_nai_model'][0]))
            return self.send(200,mem.evidence(self.path.split('/')[-1]))
        if self.path == '/health?inventory=true' and self.headers.get('Authorization') == 'Bearer session-test':
            models = [dict(name='simulator-fixture',source='ONNX',state='ready',label_count=100,input_size=448),
                      dict(name='sample.onnx',source='ONNX',state='downloaded',bytes=100)]
            return self.send(200,dict(service='wujiemeng',api_version=1,status='ready',model='simulator-fixture',mirror='local',detail='',models=models,learning=mem.health()))
        ok=self.path=='/health' and self.headers.get('Authorization')=='Bearer session-test'
        self.send(200,dict(service='wujiemeng',api_version=1,status='ready',model='simulator-fixture',mirror='local',detail='')) if ok else self.send(401,{})
    def do_POST(self):
        b=self.rfile.read(int(self.headers.get('Content-Length','0')))
        if self.path.startswith('/api/learning/'):
            if self.headers.get('Authorization')!='Bearer session-test': return self.send(401,{})
            if self.headers.get('Content-Type')!='application/json':return self.send(415,{})
            op=self.path.split('/')[-1]
            try:
                data=json.loads(b)
                return self.send(200,mem.retrieve(data) if op=='retrieve' else mem.write(op,data))
            except Problem as exc:
                return self.send(exc.status,{})
        if self.path == '/api/compare':
            ok = self.headers.get("Authorization") == "Bearer session-test" and b'name="reference"' in b and b'name="generated"' in b and b.count(b'\xff\xd8') >= 2
            return self.send(200,dict(summary='paired-test')) if ok else self.send(400,{})
        ok=self.path.startswith('/api/predict?') and 'target_nai_model=unit-nai' in self.path and b.startswith(b'\xff\xd8') and self.headers.get('Authorization')=='Bearer session-test'
        self.send(200,dict(model='fixture',revision='1',target_nai_model='unit-nai',request_id='ci',tags=[dict(tag='watercolor',category='general',score=.8)],artists=[],cache_hit=False)) if ok else self.send(400,{})
HTTPServer(('127.0.0.1',8765), Handler).serve_forever()
PY
http_pid=$!
# Wait for Python to bind the fixed target before testing a forwarded connection.
curl -fsS --noproxy '*' --retry 8 --retry-all-errors --retry-delay 1 \
    -H 'Authorization: Bearer session-test' http://127.0.0.1:8765/health >/dev/null
# Check the runner SSH account before starting the simulator.
ssh-keygen -y -f "$dir/host" | awk '{print "[127.0.0.1]:18222",$1,$2}' > "$dir/known_hosts"
ssh -fN -M -S "$dir/control" -i "$dir/device" -p 18222 \
    -o BatchMode=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$dir/known_hosts" \
    -o ExitOnForwardFailure=yes -L 127.0.0.1:18765:127.0.0.1:8765 "$(id -un)@127.0.0.1"
curl -fsS --noproxy '*' --retry 3 --retry-all-errors --retry-delay 1 -H 'Authorization: Bearer session-test' http://127.0.0.1:18765/health >/dev/null || { sudo tail -30 "$dir/sshd.log"; exit 1; }
ssh -O exit -S "$dir/control" -p 18222 "$(id -un)@127.0.0.1"
bash scripts/test-ios.sh || { sudo tail -30 "$dir/sshd.log"; exit 1; }
