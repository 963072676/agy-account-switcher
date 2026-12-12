# AGY 账号切换

为每个 Google 账号指定对应的 Chrome 个人资料后，就能从 Windows 任务栏通知区域或 macOS 菜单栏切换 Antigravity 桌面端账号。工具使用 Antigravity 自带的 Google 登录流程，不读取或备份 Google 密码、Chrome Cookie 或 Antigravity 令牌。

## 下载

| 系统 | 版本与发布说明 | 下载 | 校验文件 |
| --- | --- | --- | --- |
| [Windows 10/11 x64](#windows) | [0.1.0-preview.1](https://github.com/963072676/agy-account-switcher/releases/tag/win-v0.1.0-preview.1) | [AgySwitcher.exe](https://github.com/963072676/agy-account-switcher/releases/download/win-v0.1.0-preview.1/AgySwitcher.exe) | [SHA-256](https://github.com/963072676/agy-account-switcher/releases/download/win-v0.1.0-preview.1/AgySwitcher.exe.sha256) |
| [macOS 13 及以上](#macos) | [0.1.0](https://github.com/963072676/agy-account-switcher/releases/tag/mac-v0.1.0) | [通用 DMG（Apple 芯片和 Intel）](https://github.com/963072676/agy-account-switcher/releases/download/mac-v0.1.0/AGY-Account-Switcher-0.1.0-macOS-universal-adhoc.dmg) · 临时签名，未公证 | [SHA-256](https://github.com/963072676/agy-account-switcher/releases/download/mac-v0.1.0/AGY-Account-Switcher-0.1.0-macOS-universal-adhoc.dmg.sha256) |

## Windows

Windows 预览版是免安装的单文件程序，内置 .NET 运行时，无需管理员权限。EXE 尚未签名，系统可能提示发布者未知。请在下载目录打开 PowerShell，执行 `Get-FileHash .\AgySwitcher.exe -Algorithm SHA256`，将结果与上表的校验文件核对后再运行程序。

1. **准备登录环境。** 将 Google Chrome 稳定版和 [Antigravity 桌面应用](https://antigravity.google/download?os=windows) 安装在默认位置。两者都需要有效的 Google 签名。分别打开要使用的 Chrome 个人资料，登录对应的 Google 账号。
2. **添加账号。** 启动 `AgySwitcher.exe`，点「添加账号」，选择 Chrome 个人资料并核对邮箱。也可以在对应资料的 `chrome://version` 页面查看「个人资料路径」，手动填写最后一段目录名，如 `Default` 或 `Profile 2`。保存后点「打开资料」检查是否匹配。
3. **检测当前账号。** 只保留一个 Antigravity 主窗口，点「检测当前账号」。若未识别到邮箱，请打开 Antigravity 的「设置 → 账号」后重试。
4. **按需启用自动确认。** 「自动确认 Google 应用来源」默认关闭。仅在确认已从 Google 下载 Antigravity 后勾选。工具会核对应用签名、本次登录请求、浏览器窗口和邮箱，匹配后才会点击来源确认页的「登录」。密码、验证码和其他身份验证仍需本人完成。
5. **切换并核对结果。** 先保存工作，选中目标账号，点「切换到所选账号」并确认。若当前账号不同，工具会退出原账号，在目标账号对应的 Chrome 个人资料中打开登录页。如果系统默认浏览器也打开了登录页，请在工具新开的 Chrome 窗口中继续。切换成功以 Antigravity 账号页显示目标邮箱为准。

关闭窗口后，工具会留在任务栏通知区域。双击图标恢复窗口，右键可切换账号或退出。故障排查、诊断日志和 ARM64 构建步骤见 [Windows 详细说明](windows/README.md)。

## macOS

**Mac 0.1.0 使用临时签名，未经 Apple 公证。** 这是 Mac 版首个正式发布的版本，构建号为 3，晚于旧预览版 `2.0.0-preview.1`。下载上表的 DMG 即可，无需另装运行环境。

### 安装与首次打开

1. 下载 DMG 和同名 `.sha256` 文件，在「终端」中运行 `cd ~/Downloads && shasum -a 256 -c AGY-Account-Switcher-0.1.0-macOS-universal-adhoc.dmg.sha256`。文件位于其他目录时请相应调整路径。校验失败请勿打开。
2. 双击 DMG，把「AGY 账号切换」拖到「应用程序」，推出磁盘映像，再从「应用程序」启动。已安装旧版时，先退出旧版，尽量在原位置替换，避免出现两个菜单栏应用。
3. 如果 macOS 提示无法验证开发者，只有在确认来源可信、校验一致时，才到「系统设置 → 隐私与安全性」点「仍要打开」，再点「打开」。如果系统提示含有恶意软件或文件已损坏，请停止安装。参见 [Apple 的安全打开指南](https://support.apple.com/zh-cn/102445)。
4. 在「系统设置 → 隐私与安全性 → 辅助功能」中允许「AGY 账号切换」。换用临时签名版本后可能需要重新授权。启动后从菜单栏的双向箭头进入，先点「检测当前账号」确认能读到邮箱。

### 使用

1. 打开应用，在菜单栏点击双向箭头，进入「管理账号」并添加邮箱与 Chrome 个人资料的映射。若系统限制读取 Chrome 资料列表，可手动填写目录名称，例如 `Default` 或 `Profile 2`。
2. 选择账号前请先保存正在进行的工作。切换会退出 Antigravity 桌面端原账号。如果检测到目标账号已登录，工具会直接结束。
3. 工具会在对应的 Chrome 资料中打开本次生成的登录链接，尝试选中匹配邮箱，并在桌面端账号设置中核对结果。
4. 切换进度显示在菜单栏和可隐藏的浮窗中。点击「检测当前账号」可以重新核对桌面端的邮箱。
5. 如果 Google 要求身份验证、登录授权或页面内容无法确认，请按页面提示操作。完成后工具会继续等待桌面端核对结果。

一个 Chrome 资料可能登录多个 Google 账号，建立映射时请确认邮箱。

管理页的「自动确认 Google 应用来源」默认关闭，仅在你确认应用来自 Google 时启用。启用后，工具会核对应用签名、本次请求、登录窗口和邮箱，尝试处理特定的应用来源确认页面。身份验证仍需本人完成。

### 构建和打包

应用使用系统框架，无第三方运行时依赖。构建需要 macOS 13 或更新版本、Xcode 或 Command Line Tools 以及 Swift 5.9 或更新版本。制作 DMG 还需要 Python 3.9 以上，脚本会在项目的 `.build` 目录创建隔离环境，安装校验过的打包工具。

```sh
swift test
bash package-public.sh
```

`package-public.sh` 输出临时签名的通用 DMG 和校验文件。开发者本机可用 `bash package.sh` 生成 Apple Development 签名的 DMG。持有 Developer ID Application 证书时，可用 `bash package.sh distribution` 完成签名、公证和验证。详见 [Mac 分发与签名说明](packaging/macos/README.md)。

### 数据与限制

映射保存在 `~/Library/Application Support/AgyAccountSwitcher/accounts.json`，包括账号名称、邮箱和 Chrome 资料目录。工具会短暂读取和尽量恢复剪贴板中的登录链接。剪贴板历史、浏览器历史和系统进程信息可能留存链接，请勿公开分享。

Google 和 Antigravity 的登录界面、账号资格及地区可用性可能变化。工具不能保证所有步骤都能自动完成，也无法绕过二次验证或账号限制。自动登录及多账号使用的条款和风控风险由服务提供方决定。
