#!/bin/sh
# Builds the KYALidService sources with their tests into a temporary XCTest
# bundle and runs it. Needs no root: everything runs against fakes and a
# temporary journal folder.
set -eu

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

bundle="$work/KYALidServiceTests.xctest"
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>KYALidServiceTests</string>
	<key>CFBundleIdentifier</key>
	<string>info.marcel-dierkes.KeepingYouAwake.LidServiceTests</string>
	<key>CFBundlePackageType</key>
	<string>BNDL</string>
</dict>
</plist>
PLIST

frameworks="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/Library/Frameworks"
xcrun --sdk macosx clang -fobjc-arc -fmodules -Wall -Werror -mmacosx-version-min=13.0 -bundle \
    -I . -I ../Packages/KYASleepWakeTimer/Sources/KYASleepWakeTimer/include \
    -F "$frameworks" -Wl,-rpath,"$frameworks" \
    -framework Foundation -framework IOKit -framework Security -framework XCTest \
    KYALidPolicy.m main.m Tests/KYALidPolicyTests.m Tests/KYALidServiceConnectionTests.m \
    -o "$bundle/Contents/MacOS/KYALidServiceTests"
xcrun xctest "$bundle"
