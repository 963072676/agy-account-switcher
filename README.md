# AGY 账号切换

**Windows 预览版**　请参阅 [Windows 安装、使用与构建说明](windows/README.md)。支持 x64 与 ARM64，代码独立放在 `windows/`。以下为 macOS 说明。

macOS 菜单栏工具，通过 Antigravity 桌面应用自己的 Google 登录流程，在已保存的账号和 Chrome 个人资料之间切换。工具不读取或备份 Google 密码、Chrome Cookie 和 Antigravity token。

## 使用

1. 打开应用，在菜单栏点击双向箭头，进入「管理账号」并添加邮箱与 Chrome 个人资料的映射。若系统限制读取 Chrome 资料列表，可手动填写目录名称，例如 `Default` 或 `Profile 2`。
2. 选择账号前请先保存正在进行的工作。切换会退出 Antigravity 桌面端原账号。如果检测到目标账号已登录，工具会直接结束。
3. 工具会在对应的 Chrome 资料中打开本次生成的登录链接，尝试选中匹配邮箱，并在桌面端账号设置中核对结果。
4. 切换进度显示在菜单栏和可隐藏的浮窗中。点击「检测当前账号」可以重新核对桌面端的邮箱。
5. 如果 Google 要求身份验证、登录授权或页面内容无法确认，请按页面提示操作。完成后工具会继续等待桌面端核对结果。

首次使用时，请在「系统设置 → 隐私与安全性 → 辅助功能」中允许本工具操作界面。一个 Chrome 资料可能登录多个 Google 账号，建立映射时请确认邮箱。

管理页的「自动确认 Google 应用来源」默认关闭，仅在你确认应用来自 Google 时启用。启用后，工具会核对应用签名、本次请求、登录窗口和邮箱，尝试处理特定的应用来源确认页面。身份验证仍需本人完成。

## 构建和打包

需要 macOS 13 或更新版本、Xcode 或 Command Line Tools、Swift 5.9 或更新版本。本项目无第三方依赖。

```sh
swift test
bash build.sh
bash package.sh
```

`build.sh` 构建支持 Apple 芯片和 Intel 芯片的应用，默认保存到 `dist/AGY 账号切换.app`。`package.sh` 构建独立的压缩包并生成 SHA-256 校验文件。

构建脚本使用本机 Apple Development 证书签名，并在首次成功构建时固定证书指纹。后续构建会检查证书、应用标识和已安装版本的签名要求，以减少辅助功能授权丢失的情况。如果本机有多个开发证书，首次构建请用 `AGY_SIGNING_IDENTITY` 指定证书的 SHA-1 指纹。证书更换或系统重置权限时可能需要重新授权。

开发证书签名的压缩包适合本机测试。它没有经过 Apple 公证，其他 Mac 可能阻止打开。如果需要面向其他用户分发，应使用 Developer ID Application 证书签名，并完成 Apple 公证。

没有开发证书时，可以运行 `bash package-public.sh` 构建使用临时签名的双架构压缩包。该包未经 Apple 公证，macOS 可能阻止打开，替换其他签名的版本后也可能需要重新授予辅助功能权限。

## 数据与限制

映射保存在 `~/Library/Application Support/AgyAccountSwitcher/accounts.json`，包括账号名称、邮箱和 Chrome 资料目录。工具会短暂读取和尽量恢复剪贴板中的登录链接。剪贴板历史、浏览器历史和系统进程信息可能留存链接，请勿公开分享。

Google 和 Antigravity 的登录界面、账号资格及地区可用性可能变化。工具不能保证所有步骤都能自动完成，也无法绕过二次验证或账号限制。自动登录及多账号使用的条款和风控风险由服务提供方决定。
