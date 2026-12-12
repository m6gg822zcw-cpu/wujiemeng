#!/bin/bash
# Upgrade an installed private service, retaining the original connection and cached models.
set -euo pipefail
[[ $EUID == 0 ]] || { echo "请用 sudo bash 运行"; exit 1; }
profile=${1:?请指定模型组合，例如 wd14-v2+camie-v2 或 wd-v3}
[[ $profile =~ ^[a-z0-9+-]+$ ]] || { echo "模型名含无效字符"; exit 1; }
src=$(cd "$(dirname "$0")/.." && pwd)
root=/opt/wujiemeng-inference
state=/var/lib/wujiemeng-inference
py=$root/venv/bin/python
conf=/etc/wujiemeng-inference.env
unit=wujiemeng-inference.service
image="$src/../App/Assets.xcassets/PainterCover.imageset/cover.jpg"
[[ -x $py && -f $conf && -f $image && -f $root/server/tagger.py ]] || {
    echo "未找到标准部署或测试图，请检查仓库并先执行 server/deploy/install.sh"; exit 1;
}
exec 9>/run/lock/wujiemeng-model.lock
flock -n 9 || { echo "其他模型更新仍在进行"; exit 1; }
stage=$(mktemp -d "$root/.model-stage.XXXXXX")
backup=$(mktemp -d /etc/.wujiemeng-backup.XXXXXX)
changed=0
finish() {
    rc=$?
    trap - EXIT HUP INT TERM
    if [[ $changed == 1 ]]; then
        echo "更新失败，正在恢复原服务配置与代码。" >&2
        cp -p "$backup/"{app.py,tagger.py} "$root/server/"
        if [[ -e "$backup/composer.py" ]]; then
            cp -p "$backup/composer.py" "$root/server/"
        else
            rm -f "$root/server/composer.py"
        fi
        for file in learning.py learning_api.py; do
            if [[ -f "$backup/$file" ]]; then cp -p "$backup/$file" "$root/server/"; else rm -f "$root/server/$file"; fi
        done
        cp -p "$backup/config" "$conf"
        systemctl restart "$unit"
    fi
    rm -rf "$stage" "$backup"
    exit "$rc"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
chmod 755 "$stage"
install -m 644 "$src/"{app.py,tagger.py,composer.py,learning.py,learning_api.py} "$stage/"
install -m 644 "$src/deploy/check-live.py" "$stage/check-live.py"
install -m 644 "$image" "$stage/check.jpg"
echo "预下载并校验权重，现有服务继续运行。"
# Use systemd's EnvironmentFile parser, including custom HF_ENDPOINT quoting.
run_stage() {
    systemd-run --quiet --wait --pipe --collect --property=User=wujie-infer \
        --property=Group=wujie-infer --property=EnvironmentFile="$conf" \
        --property=WorkingDirectory="$stage" --property=NoNewPrivileges=yes \
        --property=UMask=0077 --property=ProtectHome=yes --property=PrivateTmp=yes \
        /usr/bin/env WUJIE_STATE="$state" WUJIE_MODEL="$profile" HF_HUB_DISABLE_XET=1 \
        HF_HUB_DISABLE_TELEMETRY=1 WUJIE_TEST_URL=http://127.0.0.1:8765 PYTHONDONTWRITEBYTECODE=1 "$py" "$@"
}
if [[ $profile == camie-v2+kaloscope-v2+tipo ]]; then
    # Keep the language runtime optional for the vision-only and legacy profiles.
    "$py" -m pip install --disable-pip-version-check --only-binary=llama-cpp-python \
        --extra-index-url https://abetlen.github.io/llama-cpp-python/whl/cpu "llama-cpp-python==0.3.38"
fi
run_stage -m tagger
if [[ -f "$root/server/composer.py" ]]; then cp -p "$root/server/composer.py" "$backup/"; fi
cp -p "$root/server/"{app.py,tagger.py} "$backup/"
for file in learning.py learning_api.py; do
    if [[ -f "$root/server/$file" ]]; then cp -p "$root/server/$file" "$backup/"; fi
done
cp -p "$conf" "$backup/config"
sed '/^[[:space:]]*WUJIE_MODEL[[:space:]]*=/d' "$conf" > "$backup/new"
printf '\nWUJIE_MODEL=%s\n' "$profile" >> "$backup/new"
chmod 600 "$backup/new"
changed=1
install -m 644 "$stage/"{app.py,tagger.py,composer.py,learning.py,learning_api.py} "$root/server/"
mv "$backup/new" "$conf"
systemctl restart "$unit"
run_stage check-live.py check.jpg
changed=0
echo "模型已启用并通过本机图片反推检查：$profile"
