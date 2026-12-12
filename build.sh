#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
project_dir="$PWD"
mode="${1:-development}"
signing_dir="$HOME/Library/Application Support/AgyAccountSwitcher"
signing_pin="$signing_dir/signing-identity.sha1"
app_id="local.agy.account-switcher"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Info.plist)" == "$app_id" ]] || {
    echo "应用标识已改变，停止构建。" >&2
    exit 1
}

# Local development keeps the previous signing requirement for Accessibility.
# Developer ID and ad-hoc builds must never change the pinned local identity.
case "$mode" in
    development)
        identity="${AGY_SIGNING_IDENTITY:-}"
        if [[ -e "$signing_pin" ]]; then
            pinned="$(tr -d '[:space:]' < "$signing_pin")"
            if [[ -z "$pinned" || ( -n "$identity" && "$identity" != "$pinned" ) ]]; then
                echo "本机签名指纹不匹配，停止构建。" >&2
                exit 1
            fi
            identity="$pinned"
        fi
        kind="Apple Development"
        ;;
    distribution)
        kind="Developer ID Application"
        identity="${AGY_DEVELOPER_ID:-}"
        [[ -n "$identity" ]] || { echo '缺少 AGY_DEVELOPER_ID，无法签名分发。' >&2; exit 1; }
        ;;
    adhoc) identity="-" ;;
    *) echo "usage: bash build.sh [development|adhoc|distribution]" >&2; exit 2 ;;
esac

if [[ "$mode" != adhoc ]]; then
    valid="$(security find-identity -v -p codesigning | awk -v kind="\"$kind:" 'index($0, kind) {print $2}')"
    if [[ -z "$identity" && "$mode" == development ]]; then
        identity="$valid"
    fi
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]] || ! grep -Fiqx "$identity" <<< "$valid"; then
        echo "请指定可用的 $kind 证书 SHA-1 指纹和对应私钥。不会降级为临时签名。" >&2
        exit 1
    fi
fi

build_args=(-c release --arch arm64 --arch x86_64)
swift build "${build_args[@]}"
binary_dir="$(swift build "${build_args[@]}" --show-bin-path)"
output_dir="${AGY_OUTPUT_DIR:-$project_dir/dist}"
app="$output_dir/AGY 账号切换.app"
binary="$app/Contents/MacOS/AgyAccountSwitcher"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_dir/AgyAccountSwitcher" "$binary"
cp Info.plist "$app/Contents/Info.plist"
chmod 755 "$binary"
strip -S "$binary"
for arch in arm64 x86_64; do lipo -verify_arch "$arch" "$binary"; done
art="${AGY_ARTWORK_DIR:-$project_dir/.build/mac-artwork}"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
swift packaging/macos/Artwork.swift "$art" "$version"
iconutil -c icns "$art/Switcher.iconset" -o "$app/Contents/Resources/Switcher.icns"

timestamp=--timestamp=none
if [[ "$mode" == distribution ]]; then timestamp=--timestamp; fi
codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
codesign --verify --strict --all-architectures "$app"
if [[ "$mode" != adhoc ]]; then
    codesign --verify --strict --all-architectures -R="certificate leaf = H\"$identity\"" "$app"
fi
if [[ "$mode" == distribution ]]; then
    codesign --verify --strict --all-architectures -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
elif [[ "$mode" == development ]]; then
    installed="$HOME/Applications/AGY 账号切换.app"
    if [[ -d "$installed" ]] && codesign --verify --strict -R="certificate leaf = H\"$identity\"" "$installed" >/dev/null 2>&1; then
        requirement="$(codesign -d -r- "$installed" 2>&1 | sed -n 's/^designated =>[[:space:]]*//p')"
        [[ -n "$requirement" ]] && codesign --verify --strict --all-architectures -R="$requirement" "$app" || {
            echo "新版本与本机原签名要求不匹配，停止构建。" >&2
            exit 1
        }
    fi
    if [[ ! -e "$signing_pin" ]]; then
        (umask 077; mkdir -p "$signing_dir"; printf '%s\n' "$identity" > "$signing_pin")
    fi
fi
printf 'Built (%s): %s\n' "$mode" "$app"
