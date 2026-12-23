# 票夹 · Invoice Pocket

在 Mac 上核对电子发票、统计可用金额，并按票号去重。

**[下载 v1.2.0 · Apple 芯片版](https://github.com/KMasterII/invoice-pocket/releases/download/v1.2.0/Invoice-Pocket-1.2.0-macOS-arm64.zip)**　·　[版本说明与 SHA-256 校验文件](https://github.com/KMasterII/invoice-pocket/releases/latest)

适用于 Apple 芯片 Mac，macOS 14 或更高版本。使用本地临时签名，未经 Apple Developer ID 签名和公证。macOS 可能会拦截首次打开，亦可从源码构建。

下载后解压，将 `票夹.app` 拖入「应用程序」。如需校验，请把压缩包和同版本的 `SHA256SUMS.txt` 放在同一目录，运行 `shasum -a 256 -c SHA256SUMS.txt`。

## 整理本地发票

1. 首次打开时填写购方完整抬头和税号。点击「打开文件夹」并把单页电子发票 PDF 放进去，票夹会核对发票信息和金额。
2. 按空格预览，点击或拖动发票进行整理。用完后将文件移走，若仅复制，原件仍计入库存。
3. 更换抬头时，从说明面板点击「更改购方」。各个购方的文件夹及去重记录相互独立。识别结果请对照原票核实，本工具不提供税务验真。

## 可选的 QQ 邮箱导入

在 QQ 邮箱开启 IMAP 后，点击「从邮箱下载」，输入本次使用的邮箱地址和 16 位专用授权码。请勿输入邮箱登录密码。邮箱导入需要系统 Python 3.9 或更新版本，可通过 Xcode 命令行工具安装。

仅在主动下载时，附带的 [邮件读取脚本](Resources/mail.py) 通过 TLS 连接 QQ 邮箱的 IMAP 服务。默认只读检查未读邮件，可单独确认包含已读邮件。支持 PDF 及完整的 PNG、JPEG 图片发票。授权码通过进程内的管道传递，应用不会将它存入设置、命令行或日志。

## 本机存储

购方信息保存在当前用户的应用偏好中。发票和库存记录保存在 `~/Library/Application Support/io.github.kmasterii.invoicepocket/`，未额外加密。邮件临时附件在导入结束后清理。请妥善管理发票及备份。测试使用合成数据，不连接真实邮箱。

## 从源码构建

需要安装 Xcode 及对应的 macOS SDK。在项目根目录执行以下命令。

```sh
bash build.sh
bash Tests/run.sh
```

完成后可在 `.build/票夹.app` 找到应用。
