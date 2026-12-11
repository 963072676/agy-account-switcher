#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$project_dir"

# Pin the actual certificate fingerprint, not merely the first matching name.
# TCC authorizations are tied to the application's designated requirement.
signing_dir="$HOME/Library/Application Support/AgyAccountSwitcher"
signing_pin="$signing_dir/signing-identity.sha1"
requested_identity="${AGY_SIGNING_IDENTITY:-}"
valid_identities=()
identity_count=0
while IFS= read -r fingerprint; do
    if [[ -n "$fingerprint" ]]; then
        valid_identities+=("$fingerprint")
        identity_count=$((identity_count + 1))
    fi
done < <(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')

identity_available() {
    local available
    [[ "$identity_count" -gt 0 ]] || return 1
    for available in "${valid_identities[@]}"; do
        [[ "$available" == "$1" ]] && return 0
    done
    return 1
}

if [[ -e "$signing_pin" ]]; then
    signing_identity="$(tr -d '[:space:]' < "$signing_pin")"
    if [[ -n "$requested_identity" && "$requested_identity" != "$signing_identity" ]]; then
        printf '错误：指定的签名证书与已固定的证书不同；为保留辅助功能授权，已停止构建。\n' >&2
        exit 1
    fi
elif [[ -n "$requested_identity" ]]; then
    signing_identity="$requested_identity"
elif [[ "$identity_count" -eq 1 ]]; then
    signing_identity="${valid_identities[0]}"
else
    printf '错误：请在 Xcode 中配置一个有效的 Apple Development 签名证书。\n' >&2
    if [[ "$identity_count" -gt 1 ]]; then
        printf '检测到多个证书；首次构建请用 AGY_SIGNING_IDENTITY 指定证书的 SHA-1 指纹。\n' >&2
    fi
    exit 1
fi
if [[ ! "$signing_identity" =~ ^[[:xdigit:]]{40}$ ]] || ! identity_available "$signing_identity"; then
    printf '错误：固定的 Apple Development 签名证书不可用；已停止构建，未降级为临时签名。\n' >&2
    exit 1
fi

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$project_dir/Info.plist")"
if [[ "$bundle_id" != 'local.agy.account-switcher' ]]; then
    printf '错误：Bundle ID 已改变；为保留辅助功能授权，已停止构建。\n' >&2
    exit 1
fi

build_args=(-c release --arch arm64 --arch x86_64)
swift build "${build_args[@]}"
binary_dir="$(swift build "${build_args[@]}" --show-bin-path)"
output_dir="${AGY_OUTPUT_DIR:-$project_dir/dist}"
app_dir="$output_dir/AGY 账号切换.app"
mkdir -p "$output_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$binary_dir/AgyAccountSwitcher" "$app_dir/Contents/MacOS/AgyAccountSwitcher"
cp "$project_dir/Info.plist" "$app_dir/Contents/Info.plist"
chmod 755 "$app_dir/Contents/MacOS/AgyAccountSwitcher"
# Debug symbol records can contain absolute paths from the build machine.
strip -S "$app_dir/Contents/MacOS/AgyAccountSwitcher"
codesign --force --sign "$signing_identity" --timestamp=none "$app_dir" >/dev/null
codesign --verify --strict "$app_dir"
codesign --verify --strict -R="certificate leaf = H\"$signing_identity\"" "$app_dir"

# If the installed app already uses the pinned certificate, verify that a
# new build still satisfies its designated requirement before distributing it.
installed_app="$HOME/Applications/AGY 账号切换.app"
if [[ -d "$installed_app" ]] && codesign --verify --strict -R="certificate leaf = H\"$signing_identity\"" "$installed_app" >/dev/null 2>&1; then
    installed_requirement="$(codesign -d -r- "$installed_app" 2>&1 | sed -n 's/^designated =>[[:space:]]*//p')"
    if [[ -z "$installed_requirement" ]] || ! codesign --verify --strict -R="$installed_requirement" "$app_dir" >/dev/null 2>&1; then
        printf '错误：新版本不满足已安装版本的签名要求；已停止构建。\n' >&2
        exit 1
    fi
fi
if [[ ! -e "$signing_pin" ]]; then
    (umask 077; mkdir -p "$signing_dir"; printf '%s\n' "$signing_identity" > "$signing_pin")
fi
printf 'Built: %s\n' "$app_dir"
