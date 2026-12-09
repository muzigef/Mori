# Mori

轻量的 macOS 截图与文字识别工具。拖动框选，松开后自动复制图片，按 **⌘V** 即可粘贴到支持图片的聊天、备忘录或文档中。

支持 macOS 14 及以上版本；使用 Swift、AppKit、ScreenCaptureKit 和 Vision，无第三方运行时依赖。

## 功能

- 框选截图，显示选区像素尺寸，支持 Retina 缩放与任意方向拖动。
- 松开鼠标自动复制图片，同时提供 PNG 和 TIFF 剪贴板格式。
- Esc 或右键取消，保留原剪贴板内容。
- 本机识别选区内的中英文文字；支持整屏图片复制。
- 可选菜单栏入口，全局快捷键随时调用。
- 使用普通系统剪贴板，可通过 Apple 通用剪贴板在附近的 iPhone 上粘贴。
- 固定代码签名和安装校验，避免临时签名导致每次重建后授权身份变化。

框选基于触发时鼠标所在屏幕的静态截图，不跨屏拼接。需要另一块屏幕时，取消后将鼠标移到目标屏幕再触发。

## 使用

安装并打开 `/Applications/Mori.app`，点击“屏幕录制授权…”，在系统设置中允许 Mori，按系统提示退出并重新打开。

| 快捷键 | 功能 |
| --- | --- |
| Control + Option + Command + 1 | 框选并复制图片 |
| Control + Option + Command + 2 | 框选并识别中英文文字 |
| Control + Option + Command + 3 | 复制鼠标所在整屏图片 |
| Control + Option + Command + , | 打开 / 收起控制面板，使用英文逗号键 |
| Control + Option + Command + 0 | 退出 |
| Esc / 右键 | 取消正在进行的框选 |

Esc 取消键仅在框选期间注册，结束后立即释放；即使原应用仍保留键盘焦点，也可取消。

也可点击面板的“框选截图并复制”，或在面板按回车启动截图。复制完成后，切换到目标应用按 ⌘V。

默认不显示菜单栏图标；可在面板中启用。重新打开应用或按面板快捷键可以恢复管理入口。缺少权限、快捷键冲突或截图失败时会显示控制面板及具体原因。

## 构建与安装

需要 Swift 6、Xcode Command Line Tools 和 Python 3。首次配置本机固定签名，然后构建、测试、安装：

```sh
python3 scripts/setup-signing.py
bash build.sh
bash test.sh
python3 Tests/SigningTests.py
python3 scripts/install.py
```

`setup-signing.py` 首次运行会创建本机代码签名证书及专用钥匙串，并请求 macOS 授权用于代码签名。再次运行会复用已有身份，不会自动更换证书。该设置不会添加 SSL 信任或关闭 Gatekeeper。

构建产物位于 `dist/Mori.app`，安装位置固定为 `/Applications/Mori.app`。安装前会退出旧实例并保留备份。构建或签名失败不会覆盖上次构建。

本项目提供源码和本机构建流程，不提供 Apple Developer ID 公证分发包。每台电脑应配置自己的签名资料，不要共享或上传私钥。

### 固定签名

本机签名资料保存在：

```text
~/Library/Application Support/Mori/Signing/
```

请安全备份整个目录。它不在项目的 `.build` 中，因此清理构建缓存不会删除签名身份。私钥、钥匙串密码和签名配置均不应提交到 GitHub。

签名要求同时绑定 `local.Mori` 与固定证书指纹，不绑定某次构建的代码哈希。正常更新应继续使用同一证书；不要用 `codesign --sign -` 替代失败的签名。证书丢失、过期、更换电脑或系统权限策略变化仍可能需要重新授权。

已有其他有效代码签名证书时，可以指定：

```sh
MORI_SIGNING_IDENTITY="证书的 SHA-1" \
MORI_SIGNING_KEYCHAIN="钥匙串路径" \
bash build.sh
```

`MORI_SIGNING_KEYCHAIN` 可省略；证书 SHA-1 必须是完整的 40 位十六进制指纹。

### 从旧版签名迁移

安装脚本默认拒绝覆盖使用不同签名身份的版本。确认需要迁移旧版时，只在首次迁移使用：

```sh
python3 scripts/install.py --migrate-signing
```

若系统开关已开启但当前进程仍提示没有权限，先退出 Mori，再移除系统设置中的旧 Mori 录屏记录，重新添加 `/Applications/Mori.app` 并授权、重开。

仍有失效记录时，可定向重置 **Mori 自己的**录屏授权，然后重新执行上述授权步骤：

```sh
tccutil reset ScreenCapture local.Mori
```

重置不会授予权限，也不会修改其他应用的授权。正常更新不应反复重置授权或重新创建证书。

## 验证与诊断

核心测试使用合成图片和独立剪贴板，覆盖：

- Unicode 文字、PNG/TIFF 图片往返及中英文 OCR。
- 空识别、授权失败、截图失败和取消时的剪贴板保护。
- Retina / 非整数缩放、坐标翻转、反向拖动和边界裁剪。
- 任务取消、重复触发、进程锁释放和诊断报告错误。
- 默认选区图片复制、选区 OCR、整屏入口及并发复制冲突。

安装工具测试使用临时目录，覆盖暂存 / 备份 / 安装验证 / 启动失败的回滚、构建输出恢复以及并发锁释放，不操作 `/Applications` 或真实签名密钥。

在已登录的 Mac 图形会话中，可额外运行选区交互回归：

```sh
bash test-ui.sh
```

该测试会短暂显示合成图片遮罩，将事件送入测试应用自身的处理器，验证 Esc、右键、拖动、任务取消和屏幕变化后的清理。它不读取真实屏幕，不向其他应用注入输入；真实物理键盘和全局快捷键仍需手动验证。

签名测试验证：内容更新后哈希变化但授权身份保持一致；临时签名被拒绝；证书缺失时保留已有应用。

实际截图诊断需要先完成 macOS 录屏授权：

```sh
mkdir -p .build
open -n -a /Applications/Mori.app --args \
  --diagnose "$PWD/.build/capture-diagnostics.json"
```

诊断完成后查看报告：

```sh
cat .build/capture-diagnostics.json
```

追加 `--select-region` 可手动框选并验证选区图像。报告中的 `stage`：

| 值 | 含义 |
| --- | --- |
| `capturing` / `selecting` | 截图或等待框选中 |
| `passed` | 实际截图及 PNG/TIFF 解码通过 |
| `permission-denied` | 当前应用进程尚未获得录屏授权 |
| `capture-failed` / `clipboard-failed` | 查看报告中的错误及解码状态 |
| `cancelled` | 用户取消框选 |

诊断仅保存权限、签名、尺寸和错误等元数据，不保存截图或 OCR 内容，不覆盖用户剪贴板。自动测试不替代真实鼠标交互、全局快捷键、跨设备粘贴及不同显示器配置的验证。

## 数据与权限

截图在用户触发操作时进行，不持续录屏，不读取麦克风或系统音频。OCR 在本机完成，不调用网络 AI 服务。正常截图不生成图片文件。Esc 取消监听仅在框选期间存在，不需要新增辅助功能或输入监控权限。

框选时完整屏幕画面暂存在内存中，完成后仅将选区写入剪贴板。期间若出现新的复制操作，会保留较新的内容。

其他具备相应能力的应用可能读取系统剪贴板。Mori 的窗口、进程及系统权限记录也可被其他软件或系统观察；本工具不提供防录屏或防检测保证。

## iPhone 粘贴

Mac 与 iPhone 需使用同一 Apple 账户，开启 Wi-Fi、蓝牙和接力，并保持在附近。图片需粘贴到支持图片的应用，例如备忘录。

同步由系统管理，Mori 不能强制同步或确认手机是否已收到。[Apple 通用剪贴板说明](https://support.apple.com/en-gb/102430)

## 项目结构

```text
Sources/       应用、截图、框选、OCR、剪贴板与快捷键
Assets/        应用图标与生成脚本
Tests/         核心回归与签名连续性测试
scripts/       签名配置、构建和安全替换安装脚本
Info.plist     应用元数据
```

## 停用

从面板退出或按 Control + Option + Command + 0。删除应用并在系统设置中撤销录屏权限即可停用。本工具不安装登录项或后台服务。
