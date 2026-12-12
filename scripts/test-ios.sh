#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
if [[ ! -s App/NAICatalog.tsv ]]; then python3 scripts/build_nai_catalog.py; fi
# Prefer the runtime shipped with this Xcode. A runner may also have newer Xcodes installed.
sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
destination=$(python3 - "$sdk" <<'PY'
import json, re, subprocess, sys
sdk = tuple(map(int, sys.argv[1].split(".")[:2]))
devices = json.loads(subprocess.check_output(["xcrun","simctl","list","devices","available","--json"]))["devices"]
phones = []
for runtime, group in devices.items():
    match = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = tuple(map(int, match.groups()))
    if version < (17, 0) or version > sdk:
        continue
    for device in group:
        name = device["name"]
        if name.startswith("iPhone") and device.get("isAvailable"):
            phones.append(((version, name in ("iPhone 16","iPhone 15")), device))
if not phones:
    sys.exit("没有可用的 iPhone 模拟器")
rank, phone = max(phones, key=lambda pair: pair[0])
print("Simulator:",phone["name"],rank[0],"SDK:",sdk,file=sys.stderr)
print(phone["udid"], ".".join(map(str, rank[0])))
PY
)
read -r destination_id simulator_os <<< "$destination"
# https://bugs.webkit.org/show_bug.cgi?id=293831 affects only the 18.5 simulator.
# Scope the workaround to this test invocation. Device archive settings stay unchanged.
test_settings=(ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-)
if [[ "$simulator_os" == "18.5" ]]; then
  test_settings+=(IPHONEOS_DEPLOYMENT_TARGET=18.4)
fi
# Do not launch XCTest until SpringBoard and data migration are ready.
python3 - "$destination_id" <<'PY'
import subprocess,sys
subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"], check=True, timeout=300)
PY
# XCTest retries failed cases once within this build and reports persistent failures.
xcodebuild test -retry-tests-on-failure -test-iterations 2 -project WujieAtelier.xcodeproj -scheme WujieAtelier \
  -parallel-testing-enabled NO -destination "platform=iOS Simulator,id=$destination_id" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 300 -maximum-test-execution-time-allowance 540 \
  -resultBundlePath build/StudioTests.xcresult \
  "${test_settings[@]}" | tee build/tests.log
