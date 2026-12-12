#!/bin/bash
set -euo pipefail
[[ $EUID == 0 ]] || { echo "请用 sudo bash 运行安装脚本"; exit 1; }
src="$(cd "$(dirname "$0")/../.." && pwd)"
dest=/opt/wujiemeng-inference
envfile=/etc/wujiemeng-inference.env
command -v systemctl >/dev/null || { echo "需要使用 systemd 的 Linux 主机"; exit 1; }
if ! python3 -c 'import venv,ensurepip' 2>/dev/null; then
    apt-get update
    apt-get install -y python3 python3-venv ca-certificates
fi
python3 -c 'import sys; assert sys.version_info >= (3,10), "需要 Python 3.10 或更新版本"'
id wujie-infer >/dev/null 2>&1 || useradd --system --user-group --home-dir /var/lib/wujiemeng-inference --shell /usr/sbin/nologin wujie-infer
install -d -m 755 "$dest/server/static" "$dest/Extensions/huapi-distiller"
install -m 644 "$src/server/"{app.py,tagger.py,composer.py,learning.py,learning_api.py,requirements.txt} "$dest/server/"
install -m 644 "$src/server/static/index.html" "$dest/server/static/"
install -m 644 "$src/Extensions/huapi-distiller/"{library.json,NOTICE.txt} "$dest/Extensions/huapi-distiller/"
python3 -m venv "$dest/venv"
"$dest/venv/bin/python" -m pip install --disable-pip-version-check -r "$dest/server/requirements.txt"
if [[ ! -e "$envfile" ]]; then
    (umask 077; python3 -c 'import secrets;print("WUJIE_TOKEN="+secrets.token_urlsafe(32)); print("HF_ENDPOINT=https://hf-mirror.com")' > "$envfile")
fi
if grep -Eq '^WUJIE_MODEL=camie-v2\+kaloscope-v2\+tipo$' "$envfile"; then
    "$dest/venv/bin/python" -m pip install --disable-pip-version-check --only-binary=llama-cpp-python \
        --extra-index-url https://abetlen.github.io/llama-cpp-python/whl/cpu "llama-cpp-python==0.3.38"
fi
install -m 644 "$src/server/deploy/wujiemeng-inference.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable wujiemeng-inference.service
systemctl restart wujiemeng-inference.service
echo "服务已启动，监听 127.0.0.1:8765。首次启动会下载模型。"
echo "口令保存在受保护的本机配置中，请勿分享。"
echo "查看运行记录：sudo journalctl -u wujiemeng-inference -n 30"
