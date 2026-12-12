#!/bin/bash
set -euo pipefail
[[ $EUID == 0 ]] || { echo "请用 sudo bash 运行"; exit 1; }
dir="$(cd "$(dirname "$0")" && pwd)"
base=/opt/wujiemeng-inference/server
state=/var/lib/wujiemeng-inference
name=wujiemeng-cache-cleanup
[[ -f $base/tagger.py && -d $state ]] && id wujie-infer >/dev/null || {
    echo "未找到标准私有反推服务，未安装清理任务"; exit 1;
}
install -m 644 "$dir/clean-scores.py" "$base/"
install -m 644 "$dir/$name.service" "$dir/$name.timer" /etc/systemd/system/
systemctl daemon-reload
if [[ ${1:-} == --run-now ]]; then systemctl start "$name.service"; fi
systemctl enable --now "$name.timer"
systemctl is-active "$name.timer"
journalctl --no-pager -u "$name.service" -n 6
systemctl list-timers "$name.timer" --no-pager
