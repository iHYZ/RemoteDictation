# 遥控听写 · RemoteDictation

把第一代 Apple TV Siri Remote **A1513** 变成 Mac 的按住说话按钮。把光标放进输入框，按住 Siri 键说话，松开后，应用用本机 Whisper 转写，再将文字输入原来的位置。不会自动按回车。

应用常驻菜单栏。首次安装需要管理员授权，之后可以随登录启动，日常使用无需终端。默认输出简体中文，也可以选择英语、自动识别语言，或将声音送到 BlackHole 2ch。

**[下载 Mac 安装包 · Apple Silicon · macOS 26+](https://github.com/iHYZ/RemoteDictation/releases/download/v1.0.0/RemoteDictation-1.0.0-arm64.pkg)**　[所有版本、卸载包和校验值](https://github.com/iHYZ/RemoteDictation/releases/latest)

安装包已包含应用、采集服务、Whisper 和多语言模型。无需编译、Homebrew、Python 或 Xcode。Apple PacketLogger 需要单独准备，详见[安装](#安装)。

[使用](#使用) · [数据与权限](#数据与权限) · [故障排查](#故障排查) · [开发与测试](#开发与测试) · [MIT 许可证](LICENSE)

## 兼容范围

| 项目 | 要求 |
| --- | --- |
| 遥控器 | 黑色触控板 A1513，USB/HID 产品 ID 为 `0x0266`。外观相似的 A1962 使用另一种音频格式，目前不支持 |
| Mac | 预编译安装包面向 Apple Silicon 和 macOS 26 及以上，已在 macOS 26 上测试。建议预留 2 GB 临时空间 |
| 蓝牙工具 | Apple 的 PacketLogger.app，放在 `/Applications`。需自行下载，不随源码提供 |
| 语音识别 | 安装包内置 [whisper.cpp](https://github.com/ggml-org/whisper.cpp) 和 [Whisper small 多语言模型](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-small.bin)，转写在本机完成 |
| 可选音频路由 | 只有将遥控器用作会议或录音软件的音频输入时，才需要 [BlackHole 2ch](https://existential.audio/blackhole/) |

同一台 Mac 的采集服务绑定一个登录账户。若要换账户，请先从原账户卸载。

## 安装

### 直接安装，免编译

1. 登录 [Apple Developer Downloads](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode)，下载与系统匹配的 **Additional Tools for Xcode**。打开磁盘映像，找到 **PacketLogger.app**，拖到 Mac 的「应用程序」文件夹。安装器会校验 Apple 签名。
2. 阅读[数据与权限](#数据与权限)，从 [GitHub Releases](https://github.com/iHYZ/RemoteDictation/releases/latest) 下载文件名以 `-arm64.pkg` 结尾的安装包。先退出旧版。双击安装包，按提示完成管理员验证。完成后若未自动启动，可从 Finder 打开 `~/Applications/遥控听写.app`。
3. 在「系统设置 → 隐私与安全性 → 辅助功能」中允许「遥控听写」。如果列表没有它，点 **＋**，按 **⌘⇧G**，输入 `~/Applications/遥控听写.app`。系统如提示管理后台项目，请允许相应的登录项和服务运行。
4. 在「系统设置 → 蓝牙」中连接遥控器。首次配对时靠近 Mac，同时按住 **Menu 和音量＋** 几秒，等遥控器出现在设备列表后连接。已经配对的遥控器按一下音量键即可唤醒。

> **签名说明**　安装包没有 Developer ID 发行签名，未经过 Apple 公证。如果 macOS 阻止打开，先核对下载来源与发布页 SHA-256，确认信任后再按 [Apple 官方说明](https://support.apple.com/zh-cn/102445) 操作。若出现损坏、恶意软件或校验不符提示，请停止安装。

### 从源码安装（开发者可选）

源码安装脚本接受 macOS 14 及以上的 Apple Silicon Mac，其他系统版本的蓝牙采集未逐一验证。需要安装 Xcode 或 Command Line Tools 及 [Homebrew](https://brew.sh/)。也请按上方步骤准备 PacketLogger、授权和配对。

先阅读[数据与权限](#数据与权限)，了解临时蓝牙调试的影响。将[完整源码包](https://github.com/iHYZ/RemoteDictation/archive/refs/heads/main.zip)解压到本机，双击根目录的 **[Install.command](Install.command)**。也可以使用 Git 下载并运行同一个安装器。

```bash
git clone https://github.com/iHYZ/RemoteDictation.git
cd RemoteDictation
bash install.sh
```

请用普通登录账户执行。脚本会检查 PacketLogger，用 Homebrew 安装缺少的 `speex`、`portaudio` 和 `whisper.cpp`，下载并校验约 465 MiB 的模型，构建、自测，最后通过 macOS 授权框安装专用服务并启动应用。首次需要联网。已有模型校验通过时直接复用，校验失败时不会覆盖原文件。

> 已经安装旧版的用户可以直接执行同一脚本更新。更新会退出旧应用，请先结束当前听写。升级后如果系统再次询问辅助功能权限，请重新允许。

## 使用

1. 点击任意可编辑文本框。按一下音量键唤醒遥控器，等菜单栏麦克风变为实心。
2. 按住 **Siri** 键，看到「正在聆听」后说话。每次最长 120 秒。
3. 松开按键，等「正在转写」结束。若切换了前台应用，或文本框不接受自动输入，从菜单选择「复制上次听写」。

| 菜单模式 | 输出 |
| --- | --- |
| 听写并输入文字（默认） | 直接插入文字，无需选择系统麦克风 |
| 仅用作 BlackHole 麦克风 | 在接收声音的应用中选择 BlackHole 2ch，按住 Siri 时传送声音 |
| 同时听写和输出麦克风 | 同时输出文字和音频 |

需要后两种模式时，可以运行 `brew install --cask blackhole-2ch`，按驱动提示完成安装，再从菜单重新连接。安装脚本不会更改系统默认音频设备。

## 更新与卸载

| 操作 | 方法 |
| --- | --- |
| 更新 | 在菜单栏退出旧版，运行[新版安装包](https://github.com/iHYZ/RemoteDictation/releases/latest)。源码用户也可执行 `git pull --ff-only`，再双击 `Install.command`。首次默认登录启动，更新时保留你的选择 |
| 暂时停用 | 从菜单选择「暂停使用」或「退出遥控听写」。只想取消下次自动启动时，取消勾选「登录时启动」 |
| 卸载 | 从菜单退出，运行 [RemoteDictation-Uninstall 安装包](https://github.com/iHYZ/RemoteDictation/releases/download/v1.0.0/RemoteDictation-Uninstall-1.0.0.pkg)。源码用户也可双击 [Uninstall.command](Uninstall.command)。移除应用及内置模型、偏好、登录项、专用服务和服务持有的 PacketLogger 副本。原版 PacketLogger、Homebrew 依赖、源码版共享模型缓存和日志会保留 |

## 数据与权限

音频由遥控器提供，不会回退到 Mac 麦克风。程序在内存中解码并将音频送到本地 Whisper，日常听写不生成录音文件。最近一次识别结果保留在内存中，退出后清空。部分应用需要经过临时剪贴板粘贴，程序会尝试恢复原内容。第三方剪贴板管理器可能记录该文本。

遥控器连接且功能启用时，系统服务会临时开启蓝牙 HCI 调试，**包括按键与音频跟踪，并临时跳过 PacketLogger 的日志授权检查**。此时 PacketLogger 能接触这台 Mac 上其他蓝牙设备的流量。服务按连接、启动命令、通知句柄和帧格式过滤，只向匹配当前用户及应用签名的客户端转发 A1513 音频和状态。暂停、断开、睡眠或退出后停止采集并尝试还原和校验原配置。请勿同时运行其他修改蓝牙调试配置的工具。

应用安装到 `~/Applications`，使用本地临时签名，未做发行签名或公证。系统服务只接受安装时记录的应用签名哈希，请使用安装器更新。安装路径和维护方法见 [维护文档](MAINTENANCE.md)。

## 故障排查

| 现象 | 处理 |
| --- | --- |
| 双击脚本没有运行 | 在项目根目录执行 `bash install.sh` 查看具体提示。先用 `bash install.sh --check` 可只检查环境 |
| 麦克风图标一直带斜线 | 先确认蓝牙已连接。执行下方命令查看 A1513 接口，再从菜单选「重新连接」 |
| 有聆听提示，没输入文字 | 检查是否选中了仅麦克风模式，确认辅助功能已授权，保持焦点在原文本框。尝试「复制上次听写」 |
| 无音频或服务反复连接 | 退出旧版测试脚本和其他遥控器工具。检查 PacketLogger 版本、签名和系统后台项目权限，参见[服务诊断](MAINTENANCE.md#服务诊断) |
| 源码安装时模型下载失败 | 可从上方模型链接手动下载 `ggml-small.bin`，放到 `~/.cache/whisper/`，再执行安装。预编译版无需单独下载模型 |

```bash
hidutil list --matching '{"VendorID":76,"ProductID":614}'
tail -30 ~/Library/Logs/RemoteDictation.log
```

## 开发与测试

```bash
bash install.sh --check      # 只读检查，不申请管理员权限
bash install.sh --prepare    # 准备依赖、校验模型、编译并自测，不部署
bash build.sh                # 本地构建，产物在 build/
/usr/bin/python3 -I Tests/verify.py
```

测试会合成 Speex 音频和蓝牙数据，无需遥控器、个人录音或抓包。只做离线构建与测试时，安装 `speex`、`portaudio` 后执行最后两行即可，无需 PacketLogger 或模型。实机输入验证、目录结构与打包见 [MAINTENANCE.md](MAINTENANCE.md)。

## 协议参考与第三方组件

- [open-appleremote](https://github.com/a-funk/open-appleremote) 提供第一代遥控器的输入协议与 HCI 分片研究。
- [The1TrueJoe 的 A1513 实测](https://github.com/The1TrueJoe/siri-remote/blob/main/docs/siri-remote-gen1-findings.md) 记录了启动命令与 Speex 帧结构。
- [VoiceRemote](https://github.com/ljanicijevic/voiceremote/blob/main/Sources/VoiceRemote/RemoteHID.swift) 和 [iRemote 的 A1513 修复](https://github.com/jono-shaw/iRemote/pull/2) 提供 macOS HID 路径参考。

## 许可证

本项目采用 [MIT 许可证](LICENSE)。预编译版包含 Speex、PortAudio、whisper.cpp 和 [OpenAI Whisper 模型](https://github.com/openai/whisper#license)，许可随应用附带。Apple PacketLogger 与可选的 BlackHole 由用户单独安装，适用各自的许可。
