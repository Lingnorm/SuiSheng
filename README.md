# 随声 SuiSheng

长按鼠标中键约 0.35 秒，光标旁会出现实时听写浮窗。原位松开自动复制全文。也可以点击浮窗底部的按钮，或拖到按钮上再松开。

| 取消 | 编辑 | 写入 |
| --- | --- | --- |
| 丢弃本段，保留剪贴板 | 修改全文，支持长按中键继续听写 | 在当前光标处插入文字或替换选区，保留剪贴板 |

[下载 macOS 版](https://github.com/Lingnorm/SuiSheng/releases/latest) · [使用说明](使用说明.md)

第一次打开「随声.app」时，请点击「允许访问」授权麦克风。关闭设置窗口后，随声会常驻菜单栏。识别在 Mac 上完成，首次使用某种语言时可能需要下载语言包。

直接写入其他应用需要在随声设置中点「写入其他应用 → 前往授权」，允许辅助功能。没有可用的输入框时，「写入」会置灰。编辑窗口内续写无需辅助功能权限，直接松开即可插入，按 ⌘↩ 复制整份草稿。

## 1.4 独立标点栏与液态玻璃

- 听写窗右侧的 **，。？！** 是一个独立窗口。用鼠标左键拖动顶部横条移动它，双击横条归位。点设置里的「预览浮窗」即可试用，不会开启麦克风。
- 点击标点可继续说话。在同一位置再点其他标点可以替换。按住中键拖到标点上松开，会在最终结果末尾加上该符号并复制。编辑窗口里则插入草稿。随声不会把「逗号」「句号」等词当作指令。
- 听写窗、标点栏、编辑窗口、设置和「关于我」采用系统原生的 [Liquid Glass](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)，随系统切换明暗外观。两块浮窗都不会抢走原输入框的焦点。
- 部分网页输入框会延迟更新光标。随声只重查结果，不重发文字。直接写入无法确认时，浮窗提供「编辑」和「复制全文」，不会自动打开编辑窗口。提示消失后，在下次听写前可从菜单栏「找回上次未确认的文字…」恢复。
- 优先使用通用的输入框检测。微信不提供可编辑光标且不支持 Electron 辅助功能接口时，继续使用微信兼容写入。

## 1.3 改进输入框识别

- 遇到暂时不提供光标的 Electron 窗口，随声会在听写期间通过 [Electron 的 macOS 辅助功能接口](https://www.electronjs.org/docs/latest/tutorial/accessibility)请求输入框信息。按应用提供的能力判断，无需逐个配置软件名。
- 第一次使用时可能显示「正在获取输入框…」。可以继续说话，等「写入」亮起后再松手或选择「编辑」。在 Electron 43 测试窗口中，首次准备约需 2 秒。
- 编辑窗口会复核原输入框和选区。提交时先把键盘焦点还给原窗口，再确认光标位置。无法确认时保留草稿，不重复写入。
- 适用于向 macOS 提供可编辑光标的输入框、富文本区域和 CodeMirror 编辑器。若应用仍不提供可编辑光标，按钮会保持灰色，可原位松开中键复制后按 ⌘V 粘贴。

## 1.2 新增功能

- 编辑窗口底部新增「写入」。修改或继续听写后，可把整份草稿写回原输入框的光标位置或替换原选区。没有可用目标时保留复制功能。
- 支持微信兼容写入。先点进目标聊天的输入框，再开始听写。部分微信窗口没有可供辅助功能读取的光标信息，写入后请核对输入框。如未成功，可在 5 秒内点「复制全文」后手动粘贴。随声不会自动发送消息。
- 菜单栏的「关于我」可查看留言和赞赏码，图片随应用打包，无需联网。

## 系统要求

运行需要 Apple 芯片和 macOS 26 或更新版本。项目采用 Swift 6 和系统框架 AppKit、SwiftUI、AVFoundation、Speech、ApplicationServices、ServiceManagement，无需第三方服务、API 密钥或额外的 Swift 包。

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

第一条检查手势状态、坐标、目标区域、文本和窗口布局。完整测试使用系统自带的 Tingting 合成普通话语音，通过与采集模块相同的 PCM 读取逻辑交给本地识别器。带输出路径的命令还会导出窗口布局预览。离屏渲染使用「降低透明度」时的浮窗背景，实际玻璃效果可在设置中点「预览浮窗」查看。测试使用独立的 NSPasteboard，不打开麦克风、不向其他应用发送鼠标事件，也不注册登录项。需要图形登录会话和普通话语言包。

另可运行 `./test-writing.sh` 验证实际的跨进程输入。这项检查需要终端已有辅助功能权限，权限不足时会跳过并返回 77。测试会短暂打开独立测试窗口和编辑面板，包含 AppKit 控件、本地 WebKit 页面和模拟不公开文本控件的自定义输入区。只会写入测试进程，验证原位插入、选区替换、编辑后写回、只读和密码框禁用，以及焦点变化时停止写入。测试期间请保持测试窗口在前台。

### Electron 跨进程测试

这个可选测试需要终端已有辅助功能权限。使用临时目录准备开发依赖，应用本身不依赖 Node.js。以下命令显示如何在 Electron 43 上验证。测试 Electron 36 时，可另建临时目录并改用 `electron@36.4.0`。

```sh
deps="$(mktemp -d)"
printf '{}\n' > "$deps/package.json"
npm install --prefix "$deps" --no-save --no-audit --no-fund electron@43.8.9 @codemirror/view@6.44.5 @codemirror/state@6.7.6 esbuild@0.28.2
(cd "$deps" && node -p 'require("electron")')
./test-electron.sh "$deps/node_modules"
```

测试只操作本次启动的本地示例窗口，覆盖首次获取焦点、空白输入框、中文与表情、换行、CodeMirror 6、编辑后写回、目标改变、密码框、只读区域及无真实选区的文本框。还会模拟输入框延迟更新、替换节点和拒绝输入，核对每次写入只发出一次。也可将另一个 Electron 的可执行文件路径作为第二个参数复用现有依赖。

### 手动检查

在发布前可在真实鼠标及麦克风上逐项检查以下行为。

1. 在其他应用中短按或立即拖动中键，不应启动听写。长按达到设定时间后浮窗出现，原应用仍持有输入焦点。
2. 等「正在听写」出现后说一句话，原位松手。看到「已复制到剪贴板」后用 ⌘V 验证全文。
3. 按住中键说话，拖到「取消」上松开，确认之前的剪贴板内容不变。
4. 拖到「编辑」上松开，修改文字后按 ⌘↩，确认复制修改后的内容。重复一次，用 Esc 放弃。
5. 拖入按钮再移出，确认原位松开仍复制。长文本换行时按钮不应移动。到屏幕上沿及副屏重复。
6. 按需打开「防止长按误点」，批准辅助功能后在浏览器链接上分别测试中键短按和长按。关闭后应恢复普通中键行为。
7. 先点进输入框，拖到「写入」松开，检查文字插在光标处。选中文字后再试一次，确认前后文和剪贴板不变。没有可编辑焦点时，按钮应置灰。
8. 在编辑窗口中连续长按中键，分别测试原位松开、取消本段、选区替换和 ⌘Z 撤销。确认只在按 ⌘↩ 或「复制」后更新剪贴板。
9. 在输入框中选中一段文字，开始听写并选择「编辑」。修改后点「写入」，检查前后文和剪贴板保留。换到其他输入框时原稿应保持可复制。
10. 点菜单栏图标，选择「关于我」。检查留言和图片在深浅两种外观下均完整可见。
11. 在刚启动的 Electron 应用内点进可编辑区域，等「写入」亮起后分别验证直接写入与编辑后写回。在阅读模式或不提供光标的页面上确认按钮保持灰色。
12. 在「预览浮窗」中更换标点，拖动横条后再试。开始听写时应沿用有效位置，预览文字和标点不会带入听写。双击横条应恢复到听写窗右侧。
13. 在悬浮窗和编辑窗口中分别试用四个标点。确认左键选择后能继续说话，中键拖动松开则结束本段，选择「取消」后标点不会带入下次听写。

## 代码结构

- Sources/Application.swift 和 Settings*.swift 管理菜单栏、权限、偏好设置及登录启动。
- Sources/MouseMonitor.swift 默认通过 AppKit 的[全局鼠标监听](https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents%28matching%3Ahandler%3A%29)配合应用内监听处理鼠标中键。只有用户启用保护并获得授权后才使用鼠标事件过滤器。不会监听键盘输入。
- Sources/Core.swift 集中定义长按状态、悬浮窗定位、松手区域和识别文本拼接。
- Sources/Audio.swift 用独立串行队列采集系统默认输入。进入结束流程时立刻关闭输入流。
- Sources/SpeechEngine.swift 使用 [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) 与 [SpeechDetector](https://developer.apple.com/documentation/speech/speechdetector) 做流式转写和人声检测。[AssetInventory](https://developer.apple.com/documentation/speech/assetinventory) 负责准备语言包。
- Sources/Dictation.swift 负责每次录音的生命周期、取消、编辑和唯一的程序自动复制入口。旧会话返回的结果不能提交到新会话。
- Sources/FocusedInput.swift 在听写时绑定目标，在编辑时复核原目标。标准控件通过进程、控件、选区和可编辑性校验后，优先替换 AXSelectedText，网页等控件通过定向到目标进程的 Unicode 文本事件写入。写入后核对光标，无需读取整个输入框。
- Sources/WeChatInput.swift 针对不公开输入框的微信窗口，检查窗口标识、应用身份和系统粘贴命令是否可用。专用路径不触发粘贴，不修改剪贴板，不发送回车，也不假设插入成功。
- Sources/Bubble.swift 管理两个独立的非激活面板及其拖动位置。Sources/Punctuation.swift 将手动选择的符号与语音识别的临时结果分开处理。
- Sources/TranscriptEditor.swift 使用 [NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview) 包裹草稿编辑区，负责续写和写回原选区。
- Sources/AboutWindow.swift 显示作者留言和随应用打包的 Resources/Appreciation.jpg。
- Tools/Icon.swift 在构建时绘制应用图标。
