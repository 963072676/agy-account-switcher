# Settings loaded by dmgbuild. All paths are relative to the temporary build directory.
from pathlib import Path

root = Path(defines["stage"])
app = "AGY 账号切换.app"
format = "UDZO"
filesystem = "HFS+"
files = [str(root / app)]
symlinks = {"Applications": "/Applications"}
icon = str(root / app / "Contents/Resources/Switcher.icns")
background = str(root / "Install.png")
window_rect = ((200, 160), (620, 350))
icon_locations = {app: (151, 174), "Applications": (469, 174)}
icon_size = 104
text_size = 13
# Leave the signed bundle untouched. Setting hide_extensions writes FinderInfo
# on the app, which can break strict verification on the mounted image.
