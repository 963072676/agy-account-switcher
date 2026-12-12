# AGY 账号切换 · Windows 预览版

适用于 Windows 10/11。x64 用户可从 [GitHub Releases](https://github.com/963072676/agy-account-switcher/releases) 下载 Windows 预览版的 `AgySwitcher.exe`，核对 SHA-256 后直接运行。使用 ZIP 包时请先解压。已内置 .NET 运行时，无需管理员权限。预览版未做 Authenticode 签名，系统可能显示未知发布者。ARM64 构建方法见下文。

## 首次使用

1. 安装 Google Chrome 稳定版和 [Antigravity App](https://antigravity.google/download?os=windows)，使用默认安装目录。先在 Chrome 中打开各个人资料，登录对应 Google 账号。工具面向独立桌面应用 `Antigravity.exe`，不操作 IDE 或 CLI。
2. 点「添加账号」，从列表选择 Chrome 资料或手填 `Default`、`Profile 2` 这样的目录名。可在 Chrome 的 `chrome://version` 页面查看个人资料路径。保存前核对显示名称与邮箱。可用「打开资料」验证选择。
3. 先点「检测当前账号」。使用普通用户权限运行两个应用，只保留一个 Antigravity 主窗口。若无法识别，请手动打开「设置 → 账号」再检测。如果已运行的窗口没有提供辅助功能内容，请保存工作、正常退出 Antigravity，再让工具启动它。
4. 保存工作后选中账号，点击「切换到所选账号」。已是目标账号时直接结束。需要退出时，工具会再次读取当前邮箱。它不会终止应用进程或关闭已有浏览器窗口。
5. 登录时请使用工具新打开的目标 Chrome 资料窗口。Antigravity 可能同时打开系统默认浏览器。若自动复制失败，可在桌面端前台点击「复制登录链接」，或复制一段普通文字后点「重新复制」。若提示登录请求过期，请重新发起切换以生成新链接。不要分享链接。
6. 等待 Google 返回。如果需要授权或身份验证，请本人完成。成功以桌面端账号页显示目标邮箱为准。界面变化、地区或账号受限、超时和邮箱不符均可能导致切换失败。取消只停止后续动作，已经发出的请求仍可能完成。手动登录后可点「检测当前账号」复核。

关闭窗口会隐藏到任务栏通知区域，双击图标恢复。右键菜单可直接切换、检测、管理或退出工具。

## 安全和数据

- 仅在确认应用来自 Google 后启用「自动确认 Google 应用来源」（默认关闭）。需要校验 Windows 签名、本次 OAuth 请求、同一新窗口和单标签页、30 秒内的选中操作、唯一匹配邮箱及特定确认页。页面或请求无法确认时请手动操作。不会代填密码、验证码或绕过账号限制。
- 仅识别默认 Chrome 数据目录下的普通资料。映射保存在 `%LOCALAPPDATA%\AgyAccountSwitcher\accounts.json`，字段兼容 Mac 版。不同电脑的目录编号可能对应不同用户，请逐一核对。应用来源开关单独保存在同目录。
- 通过 Windows UI Automation 操作界面，读取 Chrome 的资料列表，不读取密码、Cookie 或 Antigravity 令牌。登录链接会经过剪贴板和 Chrome 启动参数，可能留在历史记录中。自动复制前会在内存中暂存常见的文本、富文本和截图格式（总计最多 128 MiB）。成功读取链接后，只有剪贴板仍属于本次复制时才尝试恢复。遇到文件、未知格式或容量超限时保留原内容并提示手动复制。
- 已在 Windows x64 和 Antigravity 2.39.0 上实测跨账号切换。不同版本的 Electron、Chrome 或 Windows 辅助功能可能无法提供可信页面地址或可操作控件，此时仍需手动核对并完成登录。工具不修改系统默认浏览器或应用配置。

## 切换诊断

每次从工具发起切换时，程序在 `%LOCALAPPDATA%\AgyAccountSwitcher\logs` 中新建一份 `switch-*.jsonl`，最多保留最近 20 份。只读检测不会生成新文件。每行包含 UTC 时间、从开始到当前的毫秒数和一项事件。记录的内容限于检查结果、状态、数量及错误代码，不含姓名、邮箱、资料目录、页面原文、完整 URL、登录参数、剪贴板内容或令牌。日志只保存在本机。

| 事件 | 含义 |
| --- | --- |
| `Start` | `AutoConfirm` 表示本次切换是否开启来源确认。 |
| `ClipboardPreflight` / `Clipboard` | 退出前检查能否保留剪贴板，正式复制时再次检查。支持常见 Chromium 富文本的自定义 MIME 数据。预检失败会保留当前登录。 |
| `Request` | `Native` 表示桌面端请求是否符合来源确认条件。 |
| `InspectDocument` / `BrowserPage` | 页面类型、会话匹配结果、标签页数、标题和邮箱匹配情况。来源确认页使用已选账号、同一标签页和请求参数核对，只有此页可兼容地址末尾单个空的 `#`。 |
| `BrowserReadFailed` | 页面尚未就绪或无法唯一匹配。短暂的空页面可能在下次读取时恢复，`Stopped` 为真表示停止后续自动操作。 |
| `Decision` | 当前判断与原因。`Stopped` 为真表示这是本次最后一项浏览器操作，点击是否已发出请查看后续 `Invoked`。 |
| `Invoked` | 控件调用成功返回。`ChooseAccount` 表示已选账号，`ConfirmSource` 表示已点击来源确认。 |
| `Complete` | 只有 `Success` 和 `TargetMatched` 都为真才能确定桌面端已是目标账号。`Issue` 记录桌面端明确给出的拒绝原因，例如 `Location` 表示当前位置不可用。 |

## 构建和检查

安装 .NET 10 SDK 与 PowerShell 7，在仓库根目录运行以下命令。

```powershell
dotnet run --project windows/Tests -c Release
./windows/package.ps1
```

产物位于 `dist/win-x64` 和 `dist/win-arm64`，压缩包及 SHA-256 文件在 `dist`。GitHub Actions 在 Windows 上打包并运行 x64 的 `--smoke-test`，启动主窗口并通过 UI Automation 操作独立测试窗中的按钮，不读取真实映射或触发登出。另有 `--smoke-test-chrome` 检查 Google 签名、单个标签页、测试账号选择和页面切换。它会打开一个临时 Chrome 资料和本地测试页，不访问真实登录页。核心规则测试可在 macOS 和 Linux 运行。界面自动化使用 Interop.UIAutomationClient 10.19041.0，许可见随包文件。
