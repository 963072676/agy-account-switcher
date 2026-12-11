#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$project_dir"
output_dir="$project_dir/dist"
mkdir -p "$output_dir"
staging="$(mktemp -d "$output_dir/.public-package.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

build_args=(-c release --arch arm64 --arch x86_64)
swift build "${build_args[@]}"
binary_dir="$(swift build "${build_args[@]}" --show-bin-path)"
app="$staging/AGY 账号切换.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_dir/AgyAccountSwitcher" "$app/Contents/MacOS/AgyAccountSwitcher"
cp Info.plist "$app/Contents/Info.plist"
binary="$app/Contents/MacOS/AgyAccountSwitcher"
chmod 755 "$binary"
strip -S "$binary"
codesign --force --sign - --timestamp=none "$app" >/dev/null
codesign --verify --strict "$app"
for arch in arm64 x86_64; do
    lipo -verify_arch "$arch" "$binary"
done

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
    printf '错误：应用版本号格式无效。\n' >&2
    exit 1
fi
archive_name="AGY-Account-Switcher-$version-macOS-universal-adhoc.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$staging/$archive_name"
mkdir "$staging/extracted"
ditto -x -k "$staging/$archive_name" "$staging/extracted"
codesign --verify --strict "$staging/extracted/AGY 账号切换.app"
mv "$staging/$archive_name" "$output_dir/$archive_name"
(cd "$output_dir" && shasum -a 256 "$archive_name" > "$archive_name.sha256")
printf 'Archive: %s\nChecksum: %s\n' "$output_dir/$archive_name" "$output_dir/$archive_name.sha256"
