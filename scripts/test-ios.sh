#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
destination_id="$(xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin); phones=[x["udid"] for runtime,ds in sorted(d["devices"].items(), reverse=True) if "iOS" in runtime for x in ds if x["name"].startswith("iPhone") and x.get("isAvailable",False)]; assert phones, "没有可用 iPhone 模拟器"; print(phones[0])')"
xcodebuild test -project WujieAtelier.xcodeproj -scheme WujieAtelier \
  -parallel-testing-enabled NO -destination "platform=iOS Simulator,id=$destination_id" \
  -resultBundlePath build/StudioTests.xcresult \
  ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- | tee build/tests.log
