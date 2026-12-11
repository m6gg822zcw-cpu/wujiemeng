#!/bin/bash
set -euo pipefail
[[ $EUID == 0 ]] || { echo "需要 sudo"; exit 1; }
action="${1:-add}"
[[ $action == add || $action == remove ]] || { echo "用法：pair-device.sh add|remove < 设备公钥文件"; exit 2; }
read -r kind public comment || [[ -n "${public:-}" ]]
[[ "$kind" == ssh-ed25519 && "$public" =~ ^[A-Za-z0-9+/]+=*$ ]] || { echo "需要一行 App 生成的 ssh-ed25519 公钥"; exit 2; }
account=wujie-tunnel
homedir=/var/lib/wujiemeng-tunnel
keyfile="$homedir/.ssh/authorized_keys"
dir=/etc/ssh/sshd_config.d
conf="$dir/60-wujiemeng-tunnel.conf"
install -d -m 755 "$homedir" "$dir"
install -d -m 755 "$homedir/.ssh"
if id "$account" >/dev/null 2>&1; then
  [[ "$(getent passwd "$account" | cut -d: -f6)" == "$homedir" ]] || { echo "已有同名账号，请检查配置"; exit 1; }
else
  useradd --system --user-group --home-dir "$homedir" --shell /usr/sbin/nologin "$account"
  usermod --password '*' "$account"
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf '%s %s\n' "$kind" "$public" > "$work/public"
ssh-keygen -lf "$work/public" >/dev/null
cat > "$work/config" <<'EOF'
Match User wujie-tunnel
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AuthorizedKeysFile /var/lib/wujiemeng-tunnel/.ssh/authorized_keys
    AllowTcpForwarding local
    PermitOpen 127.0.0.1:8765
    AllowStreamLocalForwarding no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTTY no
    PermitTunnel no
    MaxSessions 0
Match all
EOF
if [[ -e "$conf" ]] && ! cmp -s "$conf" "$work/config"; then echo "已有自定义隧道策略，请保留并核对"; exit 1; fi
created=0
if [[ ! -e "$conf" ]]; then install -m644 "$work/config" "$conf"; created=1; fi
if ! /usr/sbin/sshd -t || ! /usr/sbin/sshd -T -C user=$account,host=localhost,addr=127.0.0.1 > "$work/effective" ||
   ! grep -Fxq 'permitopen 127.0.0.1:8765' "$work/effective" ||
   ! grep -Fxq 'allowtcpforwarding local' "$work/effective" || ! grep -Fxq 'maxsessions 0' "$work/effective" ||
   ! grep -Fxq 'allowstreamlocalforwarding no' "$work/effective"; then
  [[ $created == 0 ]] || rm "$conf"
  echo "SSH 配置校验失败，未重载 SSH，未授权设备"; exit 1
fi
systemctl reload ssh || systemctl reload sshd
# Root owns pairing files; sshd reads authorized_keys under the target uid.
chmod 0755 "$homedir/.ssh"
touch "$keyfile"; chmod 0644 "$keyfile"
exec 9>"$homedir/.pair.lock"; flock 9
stage="$(mktemp "$homedir/.ssh/keys.XXXXXX")"
awk -v key="$public" '$3 != key' "$keyfile" > "$stage"
if [[ $action == add ]]; then printf 'restrict,port-forwarding,permitopen="127.0.0.1:8765" ssh-ed25519 %s\n' "$public" >> "$stage"; fi
chmod 0644 "$stage"; mv "$stage" "$keyfile"
echo "设备密钥已更新。App 内填写 SSH 用户 wujie-tunnel 和 SSH 管理端口。主机指纹以控制台输出为准："
while read -r _ file; do test ! -f "$file.pub" || ssh-keygen -l -E sha256 -f "$file.pub"; done < <(grep '^hostkey ' "$work/effective")
