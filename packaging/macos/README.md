# Mac 分发与签名

`Info.plist` 中的 `CFBundleShortVersionString` 决定应用、安装窗口和 DMG 文件名显示的版本。发布前递增 `CFBundleVersion`，保持应用标识不变。0.1.0 的构建号为 3。

在仓库根目录运行 `swift test`，然后选择一种打包方式。打包脚本在临时目录里组装应用，挂载只读映像，核对签名、架构、文件内容和「应用程序」链接，随后将 DMG 和 SHA-256 校验文件写入 `dist/`。它不会替换已安装的应用。

| 命令 | 产物后缀 | 适用范围 |
| --- | --- | --- |
| `bash package-public.sh` | `-adhoc.dmg` | 临时签名，无开发者身份，未经 Apple 公证，首次打开可能被系统阻止。 |
| `bash package.sh` | `-development.dmg` | 使用本机 Apple Development 证书，含开发者身份信息，仅供本机使用。 |
| `bash package.sh distribution` | `-universal.dmg` | Developer ID 签名并提交 Apple 公证。公证、票据或系统检查失败即停止。 |

## 本机安装

`bash build.sh` 默认使用 Apple Development 证书，生成 `dist/AGY 账号切换.app`。如果有多张开发证书，首次构建前用 `AGY_SIGNING_IDENTITY` 指定 40 位证书 SHA-1 指纹。脚本会记住本机签名并检查已安装版本的签名要求。临时签名和分发模式不改写该记录。更换签名可能需要重新授予辅助功能权限。

## 让其他 Mac 正常验证下载的应用

1. 在 Apple Developer Program 团队中配置 [Developer ID Application 证书和私钥](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)。用 `security find-identity -v -p codesigning` 查看可用身份。选择名称以 `Developer ID Application:` 开头的证书，复制它的 40 位指纹。
2. 用 Xcode 的 `notarytool` 将公证认证信息保存到自己的钥匙串。以下示例交互式输入 Apple 账号、团队 ID 和 App 专用密码。不要将密码、私钥或导出的证书包写进项目或日志。
3. 指定证书指纹与钥匙串配置名称，执行分发构建。第一次公证可能需要等待。

```sh
xcrun notarytool store-credentials AGY-notary
export AGY_DEVELOPER_ID='<Developer ID Application 证书的 SHA-1 指纹>'
export AGY_NOTARY_PROFILE=AGY-notary
bash package.sh distribution
```

应用签名启用 Hardened Runtime 和安全时间戳。脚本再签署 DMG，按 [Apple 的打包说明](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) 只提交最外层映像。公证服务返回 `Accepted` 后，脚本将票据附到 DMG，验证票据和 Gatekeeper 评估结果，最后计算校验值。失败时可按 [Apple 公证工作流](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) 使用提交 ID 查询报告。

发布时核对本次命令输出的实际文件名，不要把之前留下的文件当作本次成功产物。只上传对应的 DMG 与同名 `.sha256`，并在一台没有安装过该应用的 Mac 上通过浏览器下载、拖入「应用程序」和启动。即使已公证，首次打开仍可能出现正常的下载确认，用户仍需[单独授予辅助功能权限](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac)。
