#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
if ! command -v xcodebuild >/dev/null; then
  echo "需要 macOS 与完整 Xcode；当前系统无法编译 iOS IPA。" >&2
  exit 1
fi
mkdir -p build
if [[ ! -s App/NAICatalog.tsv ]]; then python3 scripts/build_nai_catalog.py; fi
xcodebuild archive \
  -project WujieAtelier.xcodeproj \
  -scheme WujieAtelier \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$project_root/build/WujieAtelier.xcarchive" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  | tee build/archive.log
app="$project_root/build/WujieAtelier.xcarchive/Products/Applications/WujieAtelier.app"
test -d "$app"
python3 - "$app" <<'PY'
import pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
info = plistlib.loads((app / "Info.plist").read_bytes())
binary = (app / info["CFBundleExecutable"]).read_bytes()
assert binary[:4] in [b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'], "缺少真实 Mach-O 可执行文件"
assert info["CFBundleIdentifier"] == "com.wujie.artiststudio"
PY
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/Payload"
ditto "$app" "$staging/Payload/WujieAtelier.app"
ditto -c -k --keepParent "$staging/Payload" "$project_root/build/WujieAtelier-unsigned.ipa"
unzip -t build/WujieAtelier-unsigned.ipa
shasum -a 256 build/WujieAtelier-unsigned.ipa > build/WujieAtelier-unsigned.ipa.sha256
echo "已生成 build/WujieAtelier-unsigned.ipa，安装前需要自行签名。"
