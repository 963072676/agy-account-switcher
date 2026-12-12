"""Build and validate a universal macOS disk image from a clean staging directory."""

import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import dmgbuild

ROOT = Path(__file__).resolve().parents[2]
DIST = ROOT / "dist"
APP = "AGY 账号切换.app"
EXECUTABLE = "Contents/MacOS/AgyAccountSwitcher"


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def notarize(image):
    identity = os.environ["AGY_DEVELOPER_ID"]
    profile = os.environ["AGY_NOTARY_PROFILE"]
    run("codesign", "--force", "--sign", identity, "--timestamp", image)
    run("codesign", "--verify", "--strict", image)
    result = json.loads(subprocess.check_output([
        "xcrun", "notarytool", "submit", image, "--keychain-profile", profile,
        "--wait", "--no-progress", "--output-format", "json",
    ]))
    print(f"Apple notarization: {result.get('id')} ({result.get('status')})")
    if result.get("status") != "Accepted":
        raise SystemExit("公证未通过，未生成分发包。请用 notarytool log 查看结果。")
    run("xcrun", "stapler", "staple", image)
    run("xcrun", "stapler", "validate", image)
    run("codesign", "--verify", "--strict", image)
    run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", image)


def verify(image, stage, mode):
    run("hdiutil", "verify", image)
    mount = stage / "mounted"
    mount.mkdir()
    run("hdiutil", "attach", "-readonly", "-noautoopen", "-nobrowse", "-mountpoint", mount, image)
    try:
        app = mount / APP
        if app.is_symlink() or os.readlink(mount / "Applications") != "/Applications":
            raise SystemExit("DMG 安装布局异常。")
        run("codesign", "--verify", "--strict", "--all-architectures", app)
        for arch in ["arm64", "x86_64"]:
            run("lipo", "-verify_arch", arch, app / EXECUTABLE)
        for rel in [EXECUTABLE, "Contents/Info.plist", "Contents/Resources/Switcher.icns"]:
            if (stage / APP / rel).read_bytes() != (app / rel).read_bytes():
                raise SystemExit(f"DMG 内文件不一致: {rel}")
        signature = subprocess.check_output(["codesign", "-dv", "--verbose=4", app],
                                            stderr=subprocess.STDOUT, text=True)
        if "runtime" not in signature or (mode == "adhoc" and "Signature=adhoc" not in signature):
            raise SystemExit("DMG 签名方式与构建模式不符。")
        if mode == "distribution":
            run("spctl", "--assess", "--type", "execute", "--verbose=2", app)
    finally:
        run("hdiutil", "detach", mount)


def package(mode):
    suffix = {"development": "-development", "adhoc": "-adhoc", "distribution": ""}[mode]
    DIST.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=DIST, prefix=".mac-") as folder:
        stage = Path(folder)
        run("bash", ROOT / "build.sh", mode, cwd=ROOT,
            env=dict(os.environ, AGY_OUTPUT_DIR=folder, AGY_ARTWORK_DIR=folder))
        info = plistlib.loads((stage / APP / "Contents/Info.plist").read_bytes())
        version = info["CFBundleShortVersionString"]
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
            raise SystemExit("版本号格式无效。")
        image = stage / f"AGY-Account-Switcher-{version}-macOS-universal{suffix}.dmg"
        dmgbuild.build_dmg(str(image), f"AGY 账号切换 {version}",
                           settings_file=str(ROOT / "packaging/macos/dmg.py"),
                           defines={"stage": folder})
        if mode == "distribution":
            notarize(image)
        else:
            print("该构建未经过 Apple 公证。")
        verify(image, stage, mode)
        checksum = hashlib.sha256(image.read_bytes()).hexdigest()
        sidecar = stage / (image.name + ".sha256")
        sidecar.write_text(f"{checksum}  {image.name}\n", encoding="utf-8")
        for item in [image, sidecar]:
            item.replace(DIST / item.name)
        print(f"{DIST / image.name}\nSHA-256: {checksum}")


if __name__ == "__main__":
    package(sys.argv[1])
