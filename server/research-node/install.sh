#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
umask 077
[[ $EUID == 0 ]] || { echo "Please use sudo"; exit 1; }
cd -- "$(dirname -- "$0")"
action=${1:-check}
appdir=/opt/wujiemeng-web
webdir=/var/lib/wujiemeng-web
keyfile=$webdir/.ssh/authorized_keys
unit=wujiemeng-web.service
unitfile=/etc/systemd/system/$unit
policy=/etc/ssh/sshd_config.d/65-wujiemeng-web.conf
exec 9>/run/wujiemeng-web-install.lock
flock -n 9 || { echo "Another deployment is running"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "$*" >&2; exit 1; }
reload_ssh() { systemctl reload ssh.service || systemctl reload sshd.service; }
verify_sshd() {
    /usr/sbin/sshd -t
    /usr/sbin/sshd -T -C user=wujie-web,host=localhost,addr=127.0.0.1 > "$work/effective"
    for expected in "permitopen 127.0.0.1:18766" "maxsessions 0" "allowtcpforwarding local" \
        "disableforwarding no" "pubkeyauthentication yes" "authenticationmethods publickey" \
        "authorizedkeysfile $keyfile" "allowstreamlocalforwarding no" "passwordauthentication no"; do
        grep -Fqx "$expected" "$work/effective" || { echo "SSH policy mismatch: $expected" >&2; return 1; }
    done
}
fingerprints() {
    echo "SSH account wujie-web. Use the SHA256 host fingerprint, preferably ED25519."
    while read -r _ hostkey; do
        if [[ -r $hostkey.pub ]]; then ssh-keygen -lf "$hostkey.pub" -E sha256; fi
    done < <(grep '^hostkey ' "$work/effective")
}
health() {
    systemctl is-active --quiet "$unit" || return 1
    /usr/bin/python3 -I - <<'PY'
import socket
with socket.create_connection(("127.0.0.1",18766),3) as s:
    s.sendall(b"CONNECT check.wujiemeng.invalid:443 HTTP/1.1\r\nHost: check.wujiemeng.invalid\r\n\r\n")
    with s.makefile("rb") as output:
        if not output.readline().startswith(b"HTTP/1.1 403 ") or output.readline().strip()!=b"X-Wujie-Node: 1":
            raise SystemExit("Unexpected response on relay port")
PY
}
paired_key() {
    [[ -r "$keyfile" && ! -L "$keyfile" ]] || fail "Run install first"
    read -r kind public rest || [[ -n ${public:-} ]] || fail "Expected one SSH public key"
    [[ $kind == ssh-ed25519 && $public =~ ^[A-Za-z0-9+/]{68}$ ]] || fail "Only an Ed25519 public key is supported"
    printf '%s %s\n' "$kind" "$public" > "$work/phone.pub"
    ssh-keygen -lf "$work/phone.pub" -E sha256 >/dev/null
    if [[ $action == pair ]]; then verify_sshd; health; fi
    awk -v key="$public" '$3 != key' "$keyfile" > "$work/keys"
    if [[ $action == pair ]]; then
        printf 'restrict,port-forwarding,permitopen="127.0.0.1:18766" ssh-ed25519 %s\n' "$public" >> "$work/keys"
    fi
    stage=$(mktemp "$webdir/.ssh/keys.XXXXXX")
    install -m 0644 "$work/keys" "$stage"
    mv -fT -- "$stage" "$keyfile"
    echo "Device $action complete. Effective for new SSH connections."
    if [[ $action == pair ]]; then fingerprints; fi
}
case "$action" in
    pair|revoke) paired_key; exit ;;
    check) verify_sshd; health; fingerprints; echo "Node OK"; exit ;;
    stop) systemctl disable --now "$unit"; exit ;;
    install) ;;
    *) fail "Usage: bash install.sh install|pair|revoke|check|stop" ;;
esac
for tool in systemctl flock ssh-keygen getent useradd usermod; do command -v "$tool" >/dev/null; done
[[ -x /usr/sbin/sshd && -d /etc/ssh/sshd_config.d && -x /usr/sbin/nologin ]] || fail "Need OpenSSH drop-in support"
[[ -d /run/systemd/system ]] || fail "Require systemd"
/usr/sbin/sshd -t
/usr/bin/python3 -I -c 'import sys; assert sys.version_info >= (3,9); compile(open("relay.py","rb").read(),"relay.py","exec")'
for d in "$webdir" "$webdir/.ssh" "$appdir"; do
    [[ ! -L $d ]] || fail "Refusing symlink $d"
    if [[ -e $d ]]; then
        [[ -d $d && $(stat -c '%u:%a' "$d") == 0:755 ]] || fail "Directory conflict $d"
    fi
done
for file in "$keyfile" "$policy" "$unitfile" "$appdir/relay.py"; do
    [[ ! -L $file ]] || fail "Refusing symlink $file"
done
if [[ -e "$keyfile" ]]; then
    [[ -f "$keyfile" && $(stat -c '%u:%a' "$keyfile") == 0:644 ]] || fail "Unexpected key file ownership"
fi
if getent passwd wujie-web > "$work/passwd"; then
    [[ $(cut -d: -f6,7 "$work/passwd") == "$webdir:/usr/sbin/nologin" && -f "$policy" ]] || fail "Existing account conflict"
fi
if getent passwd wujie-relay > "$work/relay-user" && ! systemctl is-active --quiet "$unit"; then
    fail "Existing service account conflict"
fi
already=0
if [[ -e "$unitfile" || -e "$appdir/relay.py" || -e "$policy" ]]; then
    cmp -s "$unit" "$unitfile" && cmp -s relay.py "$appdir/relay.py" && cmp -s wujie-web.conf "$policy" || fail "Conflicting installation. Review before modifying."
    [[ -f "$keyfile" && -s "$work/passwd" ]] || fail "Incomplete installation"
    already=1
fi
if [[ $already == 1 ]]; then
    verify_sshd
    systemctl enable --now "$unit"
    for attempt in {1..15}; do
        if health 2>/dev/null; then fingerprints; echo "Node OK"; exit 0; fi
        sleep 0.4
    done
    fail "Existing service unavailable"
fi
[[ ! -e "$keyfile" ]] || fail "Existing key file conflict"
/usr/bin/python3 -I - <<'PY'
import socket
with socket.socket() as s:
    s.bind(("127.0.0.1",18766))
PY
created_user=0
created_keys=0
rollback() {
    trap - ERR INT TERM
    set +e
    systemctl disable --now "$unit" >/dev/null 2>&1
    rm -f -- "$unitfile" "$policy" "$appdir/relay.py"
    systemctl daemon-reload
    /usr/sbin/sshd -t && reload_ssh
    if [[ $created_user == 1 ]]; then userdel wujie-web; fi
    if [[ $created_keys == 1 && ! -s "$keyfile" ]]; then rm -f -- "$keyfile"; fi
    echo "First install failed. New service and policy removed. Check sshd and systemctl status." >&2
    exit 1
}
trap rollback ERR INT TERM
install -d -m 0755 "$webdir" "$webdir/.ssh" "$appdir"
if ! getent passwd wujie-web >/dev/null; then
    useradd --system --user-group --home-dir "$webdir" --shell /usr/sbin/nologin wujie-web
    created_user=1
    usermod --password '*' wujie-web
fi
install -m 0644 /dev/null "$keyfile"
created_keys=1
install -m 0644 relay.py "$appdir/relay.py"
install -m 0644 "$unit" "$unitfile"
install -m 0644 wujie-web.conf "$policy"
verify_sshd
systemctl daemon-reload
systemctl enable --now "$unit"
for attempt in {1..15}; do
    if health 2>/dev/null; then break; fi
    sleep 0.4
done
health
reload_ssh
trap - ERR INT TERM
fingerprints
echo "Node ready on 127.0.0.1:18766. Pair one phone public key next."
