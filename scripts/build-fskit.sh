#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:?Supply the path to the unsigned AppEnv.app staging bundle}"
EXT="$APP/Contents/Extensions/AppEnvFS.appex"
mkdir -p "$EXT/Contents/MacOS" "$APP/Contents/MacOS"
cp AppEnvFS/Info.plist "$EXT/Contents/"
swiftc -O -application-extension -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -u -Xlinker _main -parse-as-library -target "$(uname -m)-apple-macos26.0" \
    AppEnvFS/{Module,Volume}.swift -o "$EXT/Contents/MacOS/AppEnvFS"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos27.0" \
    AppEnvFS/Mount.swift -o "$APP/Contents/MacOS/appenv-mount"
entitlements=AppEnvFS/Module.entitlements
if [[ -n "${FS_PROFILE:-}" ]]; then
    entitlements="$2/module.plist"
    cp "$FS_PROFILE" "$EXT/Contents/embedded.provisionprofile"
fi
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" --entitlements "$entitlements" "$EXT"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$APP/Contents/MacOS/appenv-mount"
