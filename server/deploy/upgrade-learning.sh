#!/bin/bash
# Standard 1.9.0 install only. Never replace local customizations or restore live data automatically.
set -euo pipefail
umask 077
action=${1:-check}
[[ $EUID == 0 ]] || { echo "需要 sudo"; exit 1; }
src=$(cd "$(dirname "$0")/.." && pwd)
base=/opt/wujiemeng-inference
dest=$base/server
unit=wujiemeng-inference.service
state=/var/lib/wujiemeng-inference
config=/etc/wujiemeng-inference.env
backups=/var/backups/wujiemeng-learning
py=$base/venv/bin/python
files=(learning.py learning_api.py app.py)
[[ -d $dest && ! -L $dest && -x $py && -f $config && ! -L $config && -d $state && ! -L $state ]]
[[ $(systemctl show "$unit" -p User --value) == wujie-infer && $(systemctl show "$unit" -p WorkingDirectory --value) == "$dest" ]]
systemctl is-active --quiet "$unit"
exec 9>/run/lock/wujiemeng-model.lock
flock -n 9 || { echo "另一项升级正在运行"; exit 1; }
for name in "${files[@]}" tagger.py composer.py; do
    [[ ! -L "$dest/$name" && -f "$src/$name" && ! -L "$src/$name" ]]
done
for part in "" -wal -shm -journal; do [[ ! -L "$state/learning.sqlite3$part" ]]; done
[[ ! -L $backups ]]
stage=$(mktemp -d "$base/.learning-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
install -m 644 "$src/"{learning.py,learning_api.py,app.py} "$stage/"
install -m 644 "$src/deploy/"{check-learning.py,check-live.py} "$stage/"
install -m 644 "$src/../App/Assets.xcassets/PainterCover.imageset/cover.jpg" "$stage/check.jpg"
chmod 755 "$stage"
run_check() {
    systemd-run --quiet --wait --pipe --collect --property=User=wujie-infer \
        --property=EnvironmentFile="$config" --property=WorkingDirectory="$dest" \
        --property=NoNewPrivileges=yes --property=UMask=0077 --property=PrivateTmp=yes \
        /usr/bin/env PYTHONPATH="$dest" PYTHONDONTWRITEBYTECODE=1 WUJIE_STATE="$state" \
        WUJIE_TEST_URL=http://127.0.0.1:8765 "$py" "$stage/$@"
}
preflight() {
    for name in tagger.py composer.py; do cmp -s "$src/$name" "$dest/$name" || { echo "$name 有部署差异，请先核对"; exit 1; }; done
    if cmp -s "$stage/app.py" "$dest/app.py" && cmp -s "$stage/learning.py" "$dest/learning.py" && cmp -s "$stage/learning_api.py" "$dest/learning_api.py"; then
        run_check check-learning.py
        echo "当前版本已启用，未重启"
        exit 0
    fi
    [[ $(sha256sum "$dest/app.py" | cut -d' ' -f1) == 5e5530b8e0862d4bbd008c34061348427fa015ba6bc7b7698be6e1bacad7208b && ! -e "$dest/learning.py" && ! -e "$dest/learning_api.py" ]] || {
        echo "运行代码与标准 1.9.0 有差异，停止覆盖"; exit 1;
    }
    run_check check-learning.py --legacy
}
idle() {
    local connections
    connections=$(ss -Htn state established '( sport = :8765 )')
    [[ -z $connections ]] || { echo "仍有请求，空闲后再升级"; exit 1; }
}
restore() {
    install -m 644 "$backup/app.py" "$dest/.app.py.restore"
    mv "$dest/.app.py.restore" "$dest/app.py"
    for name in learning.py learning_api.py; do
        if cmp -s "$stage/$name" "$dest/$name"; then rm -f "$dest/$name"; fi
    done
    systemctl restart "$unit"
    run_check check-live.py "$stage/check.jpg"
    run_check check-learning.py --legacy
}
case "$action" in
    check) preflight; echo "标准旧版预检通过"; exit ;;
    apply) preflight; idle ;;
    rollback)
        [[ ${2:-} =~ ^[0-9]{8}T[0-9]{6}Z$ ]]
        backup="$backups/$2"
        [[ -d $backup && ! -L $backup && -f $backup/app.py && ! -L $backup/app.py ]]
        (cd "$backup" && sha256sum -c manifest.sha256)
        for name in "${files[@]}"; do cmp -s "$stage/$name" "$dest/$name"; done
        idle; restore; exit ;;
    *) echo "check | apply | rollback <备份编号>"; exit 2 ;;
esac
install -d -m 700 "$backups"
backup="$backups/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -m 700 "$backup"
cp -p "$dest/app.py" "$backup/"
printf '%s\n' learning.py learning_api.py > "$backup/added"
systemctl show "$unit" -p ActiveState -p User -p WorkingDirectory > "$backup/status"
systemctl show wujiemeng-cache-cleanup.timer -p ActiveState -p UnitFileState >> "$backup/status" || true
if [[ -f "$state/learning.sqlite3" ]]; then
    "$py" - "$state/learning.sqlite3" "$backup/learning.sqlite3" <<'PY'
import sqlite3,sys
with sqlite3.connect("file:"+sys.argv[1]+"?mode=ro",uri=True) as source,sqlite3.connect(sys.argv[2]) as dest:
    source.backup(dest)
    assert dest.execute("PRAGMA quick_check").fetchone()==("ok",)
PY
fi
(cd "$backup" && sha256sum -- * > manifest.sha256)
echo "Backup $backup"
idle
changed=1
cleanup() {
    code=$?
    trap - EXIT
    if [[ $changed == 1 ]]; then
        echo "回滚本次程序文件，保留学习库"
        restore || echo "请人工检查回滚状态" >&2
    fi
    rm -rf "$stage"
    exit "$code"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
for name in "${files[@]}"; do
    install -m 644 "$stage/$name" "$stage/$name.ready"
    mv "$stage/$name.ready" "$dest/$name"
done
systemctl restart "$unit"
run_check check-live.py "$stage/check.jpg"
run_check check-learning.py
changed=0
echo "学习接口与原有推理检查通过"
