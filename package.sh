#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mode="${1:-development}"
case "$mode" in
    development|adhoc) ;;
    distribution)
        : "${AGY_DEVELOPER_ID:?请指定 Developer ID Application 证书的 SHA-1 指纹}"
        : "${AGY_NOTARY_PROFILE:?请指定 notarytool 的钥匙串配置名称}"
        ;;
    *) echo "usage: bash package.sh [development|adhoc|distribution]" >&2; exit 2 ;;
esac

# Only the build machine needs dmgbuild. Never install into the user's system Python.
venv="$PWD/.build/mac-dmg"
if [[ ! -x "$venv/bin/python" ]]; then python3 -m venv "$venv"; fi
"$venv/bin/python" -m pip install --quiet --disable-pip-version-check --require-hashes \
    --only-binary=:all: -r packaging/macos/requirements.txt
"$venv/bin/python" packaging/macos/package.py "$mode"
