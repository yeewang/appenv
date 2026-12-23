#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
# Stage a fresh bundle so switching build modes cannot retain old extensions.
mkdir -p dist/bin
STAGE="$(mktemp -d "$PWD/dist/.appenv-build.XXXXXX")"
trap 'rm -r "$STAGE"' EXIT
APP_DIR="$STAGE/AppEnv.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
bash scripts/build-icon.sh
cp dist/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$BIN_DIR/AppEnvDesktop" "$APP_DIR/Contents/MacOS/AppEnvDesktop"
cp "$BIN_DIR/appenv" "$APP_DIR/Contents/MacOS/appenv"
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AppEnvDesktop</string>
<key>CFBundleIdentifier</key><string>im.bots.appenv</string>
<key>CFBundleName</key><string>AppEnv</string>
<key>CFBundleDisplayName</key><string>AppEnv</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.4</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
host_sign=(--entitlements Assets/VM.entitlements)
if [[ "${WITH_FSKIT:-1}" == 1 ]]; then
    if [[ -n "${HOST_PROFILE:-}${FS_PROFILE:-}" ]]; then
        : "${SIGN_IDENTITY:?Provide the signing identity for both profiles}"
        prepare_profile() {
            local profile="$1" bundle="$2" key="$3" source="$4" output="$5"
            security cms -D -i "$profile" > "$STAGE/profile.plist"
            local team
            team=$(plutil -extract TeamIdentifier.0 raw "$STAGE/profile.plist")
            for item in "com.apple.application-identifier=$team.$bundle" "com.apple.developer.team-identifier=$team" "$key=true"; do
                if [[ "$(/usr/libexec/PlistBuddy -c "Print :Entitlements:${item%=*}" "$STAGE/profile.plist")" != "${item#*=}" ]]; then
                    echo "Profile does not authorize $item" >&2
                    exit 1
                fi
            done
            cp "$source" "$output"
            /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $team.$bundle" "$output"
            /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $team" "$output"
        }
        prepare_profile "${HOST_PROFILE:?Missing host profile}" im.bots.appenv com.apple.developer.fskit.mount AppEnvFS/Mount.entitlements "$STAGE/host.plist"
        prepare_profile "${FS_PROFILE:?Missing extension profile}" im.bots.appenv.fs com.apple.developer.fskit.fsmodule AppEnvFS/Module.entitlements "$STAGE/module.plist"
        cp "$HOST_PROFILE" "$APP_DIR/Contents/embedded.provisionprofile"
        host_sign=(--entitlements "$STAGE/host.plist")
    fi
    bash scripts/build-fskit.sh "$APP_DIR" "$STAGE"
fi
# Local development signature. Set SIGN_IDENTITY for a Developer ID release.
codesign --force --options runtime --entitlements Assets/VM.entitlements --sign "${SIGN_IDENTITY:--}" "$APP_DIR/Contents/MacOS/appenv"
codesign --force --options runtime ${host_sign[@]+"${host_sign[@]}"} --sign "${SIGN_IDENTITY:--}" "$APP_DIR"
codesign --verify --strict "$APP_DIR/Contents/MacOS/appenv"
codesign --verify --deep --strict "$APP_DIR"
if [[ -e dist/AppEnv.app ]]; then
    swift -e 'import Darwin
        guard renamex_np(CommandLine.arguments[1], "dist/AppEnv.app", UInt32(RENAME_SWAP)) == 0
        else { perror("Replacing AppEnv.app"); exit(1) }' "$APP_DIR"
else
    mv "$APP_DIR" dist/AppEnv.app
fi
APP_DIR="$PWD/dist/AppEnv.app"
cp "$APP_DIR/Contents/MacOS/appenv" "$PWD/dist/bin/appenv"
printf 'Built: %s\nCLI: %s\n' "$APP_DIR" "$PWD/dist/bin/appenv"
