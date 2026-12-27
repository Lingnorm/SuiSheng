# 随声 SuiSheng

长按鼠标中键约 0.35 秒，光标旁会出现实时听写浮窗。原位松开自动复制全文，按 ⌘V 即可粘贴。拖到「取消」松开可丢弃本次听写，拖到「编辑」松开可修改后再复制。

[下载 macOS 版](https://github.com/Lingnorm/SuiSheng/releases/latest) · [使用说明](使用说明.md)

第一次打开「随声.app」时，请点击「允许访问」授权麦克风。关闭设置窗口后，随声会常驻菜单栏。识别在 Mac 上完成，首次使用某种语言时可能需要下载语言包。

## 系统要求

运行需要 Apple 芯片和 macOS 26 或更新版本。项目采用 Swift 6 和系统框架 AppKit、SwiftUI、AVFoundation、Speech、ServiceManagement，无需第三方服务、API 密钥或额外的 Swift 包。

## 构建

在安装了 macOS 26 或更新 SDK 的 Apple 芯片 Mac 上打开终端，进入本目录运行以下命令。

```sh
./build.sh
open build/随声.app
```

脚本使用 Xcode 或 Command Line Tools 提供的 swiftc。可通过 ./build.sh ../dist 指定输出目录。默认用本地临时签名。需要其他签名时，设置 SIGNING_IDENTITY 环境变量。请先退出已运行的版本再替换应用。重签名后 macOS 可能需要重新授权。

## 测试

```sh
./test.sh --unit
./test.sh
./test.sh ../renders
```

第一条检查手势状态、坐标、目标区域、文本和窗口布局。完整测试使用系统自带的 Tingting 合成普通话语音，通过与采集模块相同的 PCM 读取逻辑交给本地识别器。带输出路径的命令还会导出窗口预览。测试使用独立的 NSPasteboard，不打开麦克风、不向其他应用发送鼠标事件，也不注册登录项。需要图形登录会话和普通话语言包。

在发布前可在真实鼠标及麦克风上逐项检查以下行为。

1. 在其他应用中短按或立即拖动中键，不应启动听写。长按达到设定时间后浮窗出现，原应用仍持有输入焦点。
2. 等「正在听写」出现后说一句话，原位松手。看到「已复制到剪贴板」后用 ⌘V 验证全文。
3. 按住中键说话，拖到「取消」上松开，确认之前的剪贴板内容不变。
4. 拖到「编辑」上松开，修改文字后按 ⌘↩，确认复制修改后的内容。重复一次，用 Esc 放弃。
5. 拖入按钮再移出，确认原位松开仍复制。长文本换行时按钮不应移动。到屏幕上沿及副屏重复。
6. 按需打开「防止长按误点」，批准辅助功能后在浏览器链接上分别测试中键短按和长按。关闭后应恢复普通中键行为。

## 代码结构

- Sources/Application.swift 和 Settings*.swift 管理菜单栏、权限、偏好设置及登录启动。
- Sources/MouseMonitor.swift 默认通过 AppKit 的[全局鼠标监听](https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents%28matching%3Ahandler%3A%29)配合应用内监听处理鼠标中键。只有用户启用保护并获得授权后才使用鼠标事件过滤器。不会监听键盘输入。
- Sources/Core.swift 集中定义长按状态、悬浮窗定位、松手区域和识别文本拼接。
- Sources/Audio.swift 用独立串行队列采集系统默认输入。进入结束流程时立刻关闭输入流。
- Sources/SpeechEngine.swift 使用 [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) 与 [SpeechDetector](https://developer.apple.com/documentation/speech/speechdetector) 做流式转写和人声检测。[AssetInventory](https://developer.apple.com/documentation/speech/assetinventory) 负责准备语言包。
- Sources/Dictation.swift 负责每次录音的生命周期、取消、编辑和唯一的程序自动复制入口。旧会话返回的结果不能提交到新会话。
- Sources/Bubble.swift 和 TranscriptEditor.swift 分别提供不抢焦点的听写浮窗和显式进入的编辑窗口。
- Tools/Icon.swift 在构建时绘制应用图标。
