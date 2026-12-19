# 维护与验证

## 源码地图

| 文件 | 负责内容 |
| --- | --- |
| [Sources/App/App.m](Sources/App/App.m) | 菜单栏、聆听浮窗、录音状态、Whisper 子进程、焦点检查和文字输入 |
| [Sources/App/Remote.c](Sources/App/Remote.c) | IOKit 设备发现、Siri 按键、Speex 解码与可选 BlackHole 输出 |
| [Sources/Capture/Trace.m](Sources/Capture/Trace.m) | 系统服务、临时调试配置、PacketLogger 子进程和 ACL 分片重组 |
| [Resources](Resources/) | 应用元数据和菜单内使用说明 |
| [build.sh](build.sh) · [scripts/Icon.m](scripts/Icon.m) | 用 clang 构建、绘制图标、打包许可并本地签名 |
| [install.sh](install.sh) · [scripts/manage.py](scripts/manage.py) | 环境检查、依赖与模型、用户应用部署、失败恢复、卸载 |
| [scripts/service.sh](scripts/service.sh) | 在管理员授权范围内更换系统组件、核对签名并装载服务 |
| [Packaging](Packaging/) | 构建系统安装包与卸载包，隔离管理员和登录用户的文件操作 |
| [Tests](Tests/) | 离线协议测试、安装流程模拟和手动输入测试窗口 |

## 数据流

1. 主进程匹配 Apple 蓝牙设备 `004C:0266` 的按键接口 `0C/01` 和管理接口 `FF00/0B`。读到 HID 报告 `FA` 的 Siri 位后发送 `98 01`。松开后保留短暂尾音并发送 `98 00`。普通按键的 `AF` 初始化不足以启动 A1513 音频。
2. 系统服务核对控制台 UID、对端进程和安装时记录的 CDHash，通过伪终端读取 PacketLogger。它按写入 `0x001D` 的启动命令识别连接，在同一连接上重组 L2CAP/ATT 通知。部分 PacketLogger 版本合并分片后仍标注首片长度，只有完整 L2CAP 长度匹配时才接受这类数据。
3. 服务过滤句柄 `0x0023` 上的 82 字节通知。固定长度的本地消息首字节为 `0x10` 时是音频，为零时是服务状态。音频第 2–71 字节（从零开始计数）是 70 字节的 Speex WB 数据，每帧解码为 320 个 16 kHz 单声道样本。若开启 BlackHole，另写入 48 kHz 立体声。
4. 说话结束后，应用将 WAV 通过标准输入交给本机 whisper-cli。默认将中文转成简体。输入时优先写入可编辑的辅助功能属性，必要时临时粘贴。不会主动提交表单。

## 构建和验证

使用当前 Mac 的 Xcode 工具链与原生 Homebrew。脚本将 Homebrew 前缀写入构建的 Info.plist，避免依赖图形登录环境中的 PATH。用户路径在运行时解析。编译时会把当前系统主版本写入构建产物的最低版本字段，因此建议在目标 Mac 本地构建。

```bash
brew install speex portaudio
bash build.sh
/usr/bin/python3 -I Tests/verify.py
```

自测生成一帧 500 Hz 测试音并经 Speex 编码，覆盖分片、跨连接干扰、合并长度、错误句柄、缺少启动命令、残帧和音频解码。安装模拟在独立临时目录中运行，核对真实签名和文件操作。测试不弹授权框，不加载或移除系统服务。需要验证 Whisper 时可附加 `--wav /path/to/test.wav`，仅在本地显示结果，请勿提交录音。

完整安装后，以下命令可编译并打开一个独立的输入测试窗口。

```bash
xcrun clang -O2 -fobjc-arc -framework Cocoa Tests/InputCheck.m -o build/InputCheck
./build/InputCheck
```

按音量键唤醒遥控器，点进窗口，按住 Siri 说「语音输入测试成功」。确认松开后出现文字，然后再试一次。再检查切换应用时不会误输、暂停后 PacketLogger 退出、唤醒后可再次录音，以及下一次登录时的启动状态。使用 BlackHole 时，还需从接收应用确认有音量。离线测试无法代替这些步骤。

## 服务诊断

```bash
launchctl print system/local.a1513.dictation.trace
plutil -p ~/Library/LaunchAgents/local.a1513.dictation.login.plist
codesign -dv --verbose=4 ~/Applications/遥控听写.app 2>&1 | grep '^CDHash='
/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:2' /Library/LaunchDaemons/local.a1513.dictation.trace.plist
tail -30 ~/Library/Logs/RemoteDictation.log
```

最后两条哈希查询应给出相同的值。签名不匹配时，退出旧版本并重新运行安装脚本。登录项用 `open -g` 启动应用后立即结束，登录任务不常驻是正常现象。服务一直等待本用户的签名客户端，未连接时不需要 PacketLogger 进程。

| 位置 | 用途 |
| --- | --- |
| `~/Applications/遥控听写.app` | 菜单栏应用 |
| `~/Library/LaunchAgents/local.a1513.dictation.login.plist` | 可关闭的登录项 |
| `/Library/LaunchDaemons/local.a1513.dictation.trace.plist` | 系统级服务，记录安装账户的 UID 与本次构建的 CDHash |
| `/Library/PrivilegedHelperTools/local.a1513.dictation/` | root 所有的服务、Apple 签名的 PacketLogger 副本和临时恢复记录 |
| `/var/run/local.a1513.dictation/mic` | 仅安装账户可访问的 Unix 套接字 |
| `~/.cache/whisper/ggml-small.bin` | 源码版和构建脚本的模型缓存。预编译版使用应用内置的模型 |
| `~/Library/Logs/RemoteDictation.log` | 状态、时长、音量及输入统计，不包含听写正文 |

采集期间服务保存原来的 `com.apple.MobileBluetooth.debug` 域中 `HCITraces` 的状态，打开实时 HCI、RawAudioTrace、HIDTrace 及 HCISkipAuth。正常关闭时还原并读回检查。应用退出后若仍有 `restore.plist`，先确认没有其他会话，保留该文件和服务，检查系统日志。服务重启会优先尝试恢复。请勿直接删除备份、覆盖整个蓝牙偏好域或同时运行老版采集脚本。

## 制作 GitHub Release

发布机须使用 Apple Silicon 和 macOS 26 及以上，准备 Xcode 命令行工具、Homebrew 及 `brew install speex portaudio cmake`。从干净的项目目录执行以下命令，无需安装 PacketLogger 或执行管理员操作。

```bash
bash Packaging/build-release.sh
/usr/bin/python3 -I Tests/verify_release.py dist
```

发布脚本从固定版本的 whisper.cpp 构建 arm64 命令行工具，静态链接 ggml，内嵌 Metal 代码，校验并内置 Whisper small 模型。使用 pkgbuild 和 productbuild 打包。两个包均未做 Developer ID 签名或公证。上传 `dist/` 中的安装包、卸载包和 `SHA256SUMS.txt`。只上传本次校验的文件，切勿上传整个构建目录。同步更新 README 的版本链接，确保标签指向本次构建的源码。

安装器为当前控制台账户服务，仅接受启动卷。PackageKit 运行 [postinstall](Packaging/postinstall)，由登录用户执行 [user.sh](Packaging/user.sh) 完成用户目录内的更新和回滚，系统服务沿用 [service.sh](scripts/service.sh)。安装时请先退出旧版。自动测试会解开真实安装包并检查文件、签名、动态依赖和模型哈希，在临时目录中模拟部署并用上游公开样音转写。不会在测试机安装服务、修改系统偏好或重启应用。完整验证仍需要在目标 Mac 上完成管理员授权和实机输入测试。

## 更新和分享

修改应用版本时同步更新 [Info.plist](Resources/Info.plist) 和 [应用内说明](Resources/使用说明.txt)。可用 `xcrun clang-format -i Sources/App/*.[chm] Sources/Capture/Trace.m` 统一格式。执行 `bash install.sh --prepare` 后再部署。更新失败时检查安装器的错误提示，特别是是否留有待还原的服务备份。

提交需要发布的源码后，从仓库根目录导出干净的 ZIP。以下命令只打包 HEAD 跟踪的文件，未提交的修改不会包含在内。

```bash
mkdir -p dist
git archive --format=zip --prefix=RemoteDictation/ -o dist/RemoteDictation-source.zip HEAD
```

请分享发布页或源码包。单独复制 .app 会缺少与目标机器匹配的服务和授权。请勿打包 Apple 工具、安装目录、日志、个人录音或抓包。公开提交前检查 Git 作者和提交者邮箱。报告问题时，请先去除用户名、设备地址和蓝牙流量等隐私信息。

项目采用 [MIT 许可证](LICENSE)。构建时会将项目许可证与 [Speex 和 PortAudio 的许可](LICENSES/) 一同复制到应用资源目录。
