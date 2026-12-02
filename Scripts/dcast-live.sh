#!/bin/bash
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$script")/.."
repo=$PWD

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

case "${1:-}" in
    --help|-h)
        printf 'Usage: %s [--build-only | --push]\n' "$(basename "$script")"
        exit 0
        ;;
    ''|--build-only|--push) [[ $# -le 1 ]] || fail "Run with --help for usage." ;;
    *) fail "Run with --help for usage." ;;
esac
mode=${1:-}

if [[ "$mode" == --push ]]; then
    [[ "$(git branch --show-current)" == main ]] || fail "Run --push from main."
    [[ -z "$(git status --porcelain)" ]] || fail "Commit your changes before running --push."
fi

if [[ ${DCAST_LIVE_LOCKED:-} != 1 ]]; then
    export DCAST_LIVE_LOCKED=1
    exec /usr/bin/lockf -k "${TMPDIR:-/tmp}/dcast-live.lock" "$script" "$@"
fi

identity=${DCAST_SIGN_IDENTITY:-}
if [[ -z "$identity" ]]; then
    identity=$(/usr/bin/security find-identity -v -p codesigning | awk '
        /"Developer ID Application:/ { hash = $2; count++ }
        END { if (count == 1) print hash }
    ')
    [[ -n "$identity" ]] || fail "Set DCAST_SIGN_IDENTITY to a Developer ID Application identity."
fi

derived="$repo/build/DcastDerivedData"
product="$derived/Build/Products/Debug/Dcast.app"
installed=/Applications/Dcast.app

printf 'Building Dcast…\n'
xcodebuild -quiet -project Tinycast.xcodeproj -scheme Tinycast -configuration Debug \
    -xcconfig Config/Dcast.xcconfig -derivedDataPath "$derived" \
    CODE_SIGN_IDENTITY="$identity" build

bundle_id() {
    /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist"
}

/usr/bin/codesign --verify --deep --strict "$product"
if [[ "$mode" == --build-only ]]; then
    printf '%s\n' "$product"
    exit 0
fi

bundle=$(bundle_id "$product")
app_control() {
    xcrun swift "$repo/Scripts/dcast-app.swift" "$1" "$bundle" "$installed"
}

if [[ -e "$installed" ]]; then
    [[ ! -L "$installed" && "$(bundle_id "$installed")" == "$bundle" ]] \
        || fail "An unrelated bundle already exists at $installed."
    requirement=$(/usr/bin/codesign -d -r- "$installed" 2>&1 | sed -n 's/^designated => //p')
    [[ -n "$requirement" ]] || fail "Could not read the installed Dcast signing requirement."
    /usr/bin/codesign --verify -R "=$requirement" "$product"
    if manifest=$(/usr/sbin/mtree -c -n -k type,mode,link,sha256digest -p "$product") &&
        differences=$(/usr/sbin/mtree -p "$installed" <<< "$manifest") &&
        [[ -z "$differences" ]] &&
        /usr/bin/codesign --verify --deep --strict "$installed"; then
        if ! app_control running; then
            /usr/bin/open -g -a "$installed"
        fi
        app_control wait
        printf 'Dcast is already up to date at %s.\n' "$installed"
        if [[ "$mode" == --push ]]; then git push origin HEAD:main; fi
        exit 0
    fi
fi

stage=$(mktemp -d /Applications/.dcast-install.XXXXXX)
previous="$stage/previous.app"
keep_stage=false
finish() {
    if ! "$keep_stage"; then rm -rf -- "$stage"; fi
}
trap finish EXIT

/usr/bin/ditto "$product" "$stage/Dcast.app"
/usr/bin/codesign --verify --deep --strict "$stage/Dcast.app"

app_control quit
if [[ -e "$installed" ]]; then
    keep_stage=true
    mv "$installed" "$previous"
fi
if mv "$stage/Dcast.app" "$installed" && /usr/bin/open -g -a "$installed" && app_control wait; then
    keep_stage=false
else
    if app_control quit && { [[ ! -e "$installed" ]] || mv "$installed" "$stage/failed.app"; }; then
        if [[ -d "$previous" ]] && mv "$previous" "$installed"; then
            keep_stage=false
            /usr/bin/open -g -a "$installed"
        fi
    fi
    if "$keep_stage"; then
        fail "Dcast did not start. The previous app is at $previous."
    fi
    fail "Dcast did not start."
fi

printf 'Dcast is live at %s.\n' "$installed"
if [[ "$mode" == --push ]]; then git push origin HEAD:main; fi
