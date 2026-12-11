#!/bin/bash
# Builds AudioControl.app into ./build. Pass --install to copy it to /Applications.
# Signs ad hoc unless --bundle-id or --cert IDENTITY is given.
set -euo pipefail
cd "$(dirname "$0")"

USAGE="Usage: $0 [--install] [--adhoc | --bundle-id | --cert IDENTITY]"
INSTALL=false
# Signing: ad hoc by default. Permissions (Accessibility, Keychain) are tied to the designated requirement:
#   --adhoc      the build's hash, so they are lost on every rebuild
#   --bundle-id  ad hoc, with the bundle identifier as the requirement
#   --cert       IDENTITY, a certificate in the keychain
SIGN_MODE=adhoc
SIGN_IDENTITY=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install) INSTALL=true ;;
        --adhoc) SIGN_MODE=adhoc ;;
        --bundle-id) SIGN_MODE=bundle-id ;;
        --cert)
            [[ $# -ge 2 ]] || { echo "$USAGE" >&2; exit 2; }
            SIGN_MODE=cert
            SIGN_IDENTITY=$2
            shift
            ;;
        *) echo "$USAGE" >&2; exit 2 ;;
    esac
    shift
done

# Signs the bundle or binary $1 as SIGN_MODE says; further arguments go to codesign.
sign() {
    local target=$1
    shift
    case "$SIGN_MODE" in
        adhoc) codesign --force --sign - "$@" "$target" ;;
        cert) codesign --force --sign "$SIGN_IDENTITY" "$@" "$target" ;;
        bundle-id)
            local id="" args=("$@") i
            if [[ -d "$target" ]]; then
                id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$target/Contents/Info.plist")
            fi
            for ((i = 0; i < ${#args[@]}; i++)); do
                [[ "${args[i]}" == --identifier ]] && id=${args[i + 1]}
            done
            codesign --force --sign - --requirements "=designated => identifier \"$id\"" "$@" "$target"
            ;;
    esac
}

swift build -c release

APP=build/AudioControl.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O Tools/IconRenderer/main.swift -o build/icon-renderer
build/icon-renderer appicon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/AudioControl "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
sign "$APP"
echo "Built $APP"

if $INSTALL; then
    pkill -x AudioControl || true
    rm -rf /Applications/AudioControl.app
    cp -R "$APP" /Applications/
    echo "Installed /Applications/AudioControl.app"
fi
