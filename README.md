# AGY 账号切换

为每个 Google 账号指定对应的 Chrome 个人资料后，就能从 Windows 任务栏通知区域或 macOS 菜单栏切换 Antigravity 桌面端账号。工具使用 Antigravity 自带的 Google 登录流程，不读取或备份 Google 密码、Chrome Cookie 或 Antigravity 令牌。

## 下载

| 系统 | 版本与发布说明 | 下载 | 校验文件 |
| --- | --- | --- | --- |
| [Windows 10/11 x64](#windows) | [0.1.0-preview.1](https://github.com/963072676/agy-account-switcher/releases/tag/win-v0.1.0-preview.1) | [AgySwitcher.exe](https://github.com/963072676/agy-account-switcher/releases/download/win-v0.1.0-preview.1/AgySwitcher.exe) | [SHA-256](https://github.com/963072676/agy-account-switcher/releases/download/win-v0.1.0-preview.1/AgySwitcher.exe.sha256) |
| [macOS 13 及以上](#macos) | [2.0.0-preview.1](https://github.com/963072676/agy-account-switcher/releases/tag/v2.0.0-preview.1) | [通用 ZIP（Apple 芯片和 Intel）](https://github.com/963072676/agy-account-switcher/releases/download/v2.0.0-preview.1/AGY-Account-Switcher-2.0.0-macOS-universal-adhoc.zip) | [SHA-256](https://github.com/963072676/agy-account-switcher/releases/download/v2.0.0-preview.1/AGY-Account-Switcher-2.0.0-macOS-universal-adhoc.zip.sha256) |

## Windows

Windows 预览版是免安装的单文件程序，内置 .NET 运行时，无需管理员权限。EXE 尚未签名，系统可能提示发布者未知。请在下载目录打开 PowerShell，执行 `Get-FileHash .\AgySwitcher.exe -Algorithm SHA256`，将结果与上表的校验文件核对后再运行程序。

1. **准备登录环境。** 将 Google Chrome 稳定版和 [Antigravity 桌面应用](https://antigravity.google/download?os=windows) 安装在默认位置。两者都需要有效的 Google 签名。分别打开要使用的 Chrome 个人资料，登录对应的 Google 账号。
2. **添加账号。** 启动 `AgySwitcher.exe`，点「添加账号」，选择 Chrome 个人资料并核对邮箱。也可以在对应资料的 `chrome://version` 页面查看「个人资料路径」，手动填写最后一段目录名，如 `Default` 或 `Profile 2`。保存后点「打开资料」检查是否匹配。
3. **检测当前账号。** 只保留一个 Antigravity 主窗口，点「检测当前账号」。若未识别到邮箱，请打开 Antigravity 的「设置 → 账号」后重试。
4. **按需启用自动确认。** 「自动确认 Google 应用来源」默认关闭。仅在确认已从 Google 下载 Antigravity 后勾选。工具会核对应用签名、本次登录请求、浏览器窗口和邮箱，匹配后才会点击来源确认页的「登录」。密码、验证码和其他身份验证仍需本人完成。
5. **切换并核对结果。** 先保存工作，选中目标账号，点「切换到所选账号」并确认。若当前账号不同，工具会退出原账号，在目标账号对应的 Chrome 个人资料中打开登录页。如果系统默认浏览器也打开了登录页，请在工具新开的 Chrome 窗口中继续。切换成功以 Antigravity 账号页显示目标邮箱为准。

关闭窗口后，工具会留在任务栏通知区域。双击图标恢复窗口，右键可切换账号或退出。故障排查、诊断日志和 ARM64 构建步骤见 [Windows 详细说明](windows/README.md)。

## macOS

下载并解压通用 ZIP。预览版使用临时签名，未经 Apple 公证，macOS 可能阻止打开。

### 使用

1. 打开应用，在菜单栏点击双向箭头，进入「管理账号」并添加邮箱与 Chrome 个人资料的映射。若系统限制读取 Chrome 资料列表，可手动填写目录名称，例如 `Default` 或 `Profile 2`。
2. 选择账号前请先保存正在进行的工作。切换会退出 Antigravity 桌面端原账号。如果检测到目标账号已登录，工具会直接结束。
3. 工具会在对应的 Chrome 资料中打开本次生成的登录链接，尝试选中匹配邮箱，并在桌面端账号设置中核对结果。
4. 切换进度显示在菜单栏和可隐藏的浮窗中。点击「检测当前账号」可以重新核对桌面端的邮箱。
5. 如果 Google 要求身份验证、登录授权或页面内容无法确认，请按页面提示操作。完成后工具会继续等待桌面端核对结果。

首次使用时，请在「系统设置 → 隐私与安全性 → 辅助功能」中允许本工具操作界面。一个 Chrome 资料可能登录多个 Google 账号，建立映射时请确认邮箱。

管理页的「自动确认 Google 应用来源」默认关闭，仅在你确认应用来自 Google 时启用。启用后，工具会核对应用签名、本次请求、登录窗口和邮箱，尝试处理特定的应用来源确认页面。身份验证仍需本人完成。

### 构建和打包

需要 macOS 13 或更新版本、Xcode 或 Command Line Tools、Swift 5.9 或更新版本。macOS 版无第三方依赖。

```sh
swift test
bash build.sh
bash package.sh
```

`build.sh` 构建支持 Apple 芯片和 Intel 芯片的应用，默认保存到 `dist/AGY 账号切换.app`。`package.sh` 构建独立的压缩包并生成 SHA-256 校验文件。

构建脚本使用本机 Apple Development 证书签名，并在首次成功构建时固定证书指纹。后续构建会检查证书、应用标识和已安装版本的签名要求，以减少辅助功能授权丢失的情况。如果本机有多个开发证书，首次构建请用 `AGY_SIGNING_IDENTITY` 指定证书的 SHA-1 指纹。证书更换或系统重置权限时可能需要重新授权。

开发证书签名的压缩包适合本机测试。它没有经过 Apple 公证，其他 Mac 可能阻止打开。如果需要面向其他用户分发，应使用 Developer ID Application 证书签名，并完成 Apple 公证。

没有开发证书时，可以运行 `bash package-public.sh` 构建使用临时签名的双架构压缩包。该包未经 Apple 公证，macOS 可能阻止打开，替换其他签名的版本后也可能需要重新授予辅助功能权限。

### 数据与限制

映射保存在 `~/Library/Application Support/AgyAccountSwitcher/accounts.json`，包括账号名称、邮箱和 Chrome 资料目录。工具会短暂读取和尽量恢复剪贴板中的登录链接。剪贴板历史、浏览器历史和系统进程信息可能留存链接，请勿公开分享。

Google 和 Antigravity 的登录界面、账号资格及地区可用性可能变化。工具不能保证所有步骤都能自动完成，也无法绕过二次验证或账号限制。自动登录及多账号使用的条款和风控风险由服务提供方决定。
