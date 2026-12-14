#!/usr/bin/env bash
# For the disposable Ubuntu Actions runner only.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted ]]
cd "$(dirname "$0")"
python3 test_relay.py -v
sudo systemctl start ssh
sudo bash install.sh install
sudo bash install.sh install
sudo bash install.sh check
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ssh-keygen -q -t ed25519 -N '' -f "$tmp/phone"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/other"
sudo bash install.sh pair < "$tmp/phone.pub"
sudo bash install.sh pair < "$tmp/phone.pub"
test "$(sudo wc -l /var/lib/wujiemeng-web/.ssh/authorized_keys | awk '{print $1}')" = 1
for key in /etc/ssh/ssh_host_*_key.pub; do awk '{print "127.0.0.1",$1,$2}' "$key"; done > "$tmp/known"
options=(-o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$tmp/known")
if ssh "${options[@]}" -i "$tmp/other" -W 127.0.0.1:18766 wujie-web@127.0.0.1 </dev/null; then exit 1; fi
if ssh "${options[@]}" -i "$tmp/phone" -W 127.0.0.1:8765 wujie-web@127.0.0.1 </dev/null; then exit 1; fi
ssh "${options[@]}" -i "$tmp/phone" -fN -M -S "$tmp/control" -o ExitOnForwardFailure=yes \
    -L 127.0.0.1:19766:127.0.0.1:18766 wujie-web@127.0.0.1
proxy=http://127.0.0.1:19766
curl --noproxy '' -x "$proxy" -sSfL --max-time 30 -o "$tmp/site" https://novelai.quicktagcloud.com/
test -s "$tmp/site"
curl --noproxy '' -x "$proxy" -sSfL --max-time 30 -o "$tmp/sample" https://github.githubassets.com/favicons/favicon.png
python3 - "$tmp/sample" <<'PY'
import pathlib, sys
data=pathlib.Path(sys.argv[1]).read_bytes()
assert data.startswith(b"\x89PNG") and len(data)>100
print("SSH relay received PNG bytes",len(data))
PY
if curl --noproxy '' -x "$proxy" -sf --max-time 4 https://check.wujiemeng.invalid/; then exit 1; fi
ssh -S "$tmp/control" -O exit wujie-web@127.0.0.1
sudo bash install.sh revoke < "$tmp/phone.pub"
if ssh "${options[@]}" -i "$tmp/phone" -W 127.0.0.1:18766 wujie-web@127.0.0.1 </dev/null; then exit 1; fi
sudo bash install.sh stop
if systemctl is-active --quiet wujiemeng-web.service; then exit 1; fi
echo "SSH_NODE_TEST_SUCCESS"
