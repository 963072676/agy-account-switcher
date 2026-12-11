#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
output_dir="$project_dir/dist"
mkdir -p "$output_dir"
staging="$(mktemp -d "$output_dir/.package.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

AGY_OUTPUT_DIR="$staging" bash "$project_dir/build.sh"
app="$staging/AGY 账号切换.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
    printf '错误：应用版本号格式无效。\n' >&2
    exit 1
fi

binary="$app/Contents/MacOS/AgyAccountSwitcher"
for arch in arm64 x86_64; do
    if ! lipo -verify_arch "$arch" "$binary"; then
        printf '错误：构建产物缺少 %s 架构。\n' "$arch" >&2
        exit 1
    fi
done
codesign --verify --strict "$app"
archive_name="AGY-Account-Switcher-$version-macOS-universal-development.zip"
archive="$output_dir/$archive_name"
ditto -c -k --sequesterRsrc --keepParent "$app" "$staging/$archive_name"

# Verify the archived bundle before replacing any existing release package.
mkdir "$staging/extracted"
ditto -x -k "$staging/$archive_name" "$staging/extracted"
codesign --verify --strict "$staging/extracted/AGY 账号切换.app"
mv "$staging/$archive_name" "$archive"
(cd "$output_dir" && shasum -a 256 "$archive_name" > "$archive_name.sha256")
printf 'Archive: %s\nChecksum: %s\n' "$archive" "$archive.sha256"
