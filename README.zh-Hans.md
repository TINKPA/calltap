# CallTap

[English](README.md)

CallTap 是一个 macOS 菜单栏应用：发现你在通话时，把通话录成对齐的两条音轨——对方的声音直接取自通话应用自己的音频输出，你的声音取自麦克风。通话结束后，它在本机把两条音轨转成文字，标好 **我** 和 **对方**，再用 Apple 的设备端模型写一份摘要。所有数据都不离开你的 Mac。

支持 FaceTime（包括接力到 Mac 上的 iPhone 电话）、Zoom、Teams、微信、WhatsApp、Slack 抱团、Chrome / Edge / Arc / Brave / Safari 里的网页会议，也可以自己添加应用。其中 FaceTime 和 Zoom 已在真实通话中验证；目录里的其他应用在有人确认之前都标为未验证（`calltap catalog` 可查看）。

免费开源，[MIT 许可证](LICENSE)。本项目与其他同名为 “calltap” 的仓库无关。

## 截图

_菜单栏、询问面板和资料库窗口的截图将随首个正式版一起补上。_

## 系统要求

| 功能 | macOS |
|---|---|
| 录音 | 14.4 及以上 |
| 转写（设备端 `SpeechAnalyzer`） | 26 及以上；14.4–15 只支持已安装听写模型的语言 |
| 摘要（Apple Foundation Models） | 26 及以上，并开启 Apple 智能 |

旧系统照常录音；缺少的功能会在设置里标注“需要 macOS 26”。

## 安装

**磁盘映像。** 从 [Releases](https://github.com/tinkpa/calltap/releases) 下载 `CallTap-<版本>.dmg`，打开后把 CallTap 拖进“应用程序”。请从“应用程序”文件夹打开，不要直接在磁盘映像或“下载”里打开。

**Homebrew。**

```sh
brew install --cask tinkpa/tap/calltap
```

Homebrew 官方 cask 仓库只收经过公证的应用，所以 CallTap 用自己的 tap；上面这种带完整前缀的写法会自动添加并信任它。

### 首次打开：仍要打开

CallTap 用项目自己的证书签名，但没有经过 Apple 公证（公证需要付费开发者账号），因此 macOS 会拦下第一次启动。**macOS 15 起，右键 › 打开已经不能绕过这一步。** 只需做一次：

1. 在“应用程序”里打开 CallTap。macOS 提示无法验证该应用，点 **完成**（不要点“移到废纸篓”）。
2. 打开 **系统设置 › 隐私与安全性**，滚动到“安全性”部分，在 CallTap 那条提示旁点 **仍要打开**。这个按钮在第 1 步之后大约保留一小时。
3. 输入密码，再点 **打开**。

以后无论是应用内更新还是 `brew upgrade`，新版本都用同一张证书签名，打开时不会再被拦，已授予的权限也会保留。详情及终端替代方法见 [docs/INSTALL.md](docs/INSTALL.md)。

## 权限

首次设置时请求麦克风、系统录音和通知；可选权限只在需要它的功能运行或被打开时才请求。设置 › 权限 里可以看到每一项的状态。

| 权限 | 用途 | 在哪里修改 |
|---|---|---|
| 麦克风 | 录你这一侧 | 隐私与安全性 › 麦克风 |
| 系统录音 | 从通话应用的输出录对方（Core Audio 进程 tap） | 隐私与安全性 › 录屏与系统录音 |
| 通知（可选） | 逐字稿或摘要完成时提醒你 | 通知 |
| 语音识别 | 仅当 macOS 要求时才请求，用于设备端转写 | 隐私与安全性 › 语音识别 |
| 自动化（按浏览器，可选） | 读取标签页地址，区分会议和视频；浏览器第一次像在开会时请求 | 隐私与安全性 › 自动化 |
| 辅助功能（可选） | 设置 › 浏览器 › “更好的浏览器检测”（默认关闭）：读取窗口标题，也适用于 Firefox | 隐私与安全性 › 辅助功能 |

macOS 没有提供读取“系统录音”权限状态的接口。权限关闭时，对方那条音轨会录成完全静音；CallTap 发现应用在出声而远端音轨一直是精确的零时，会提醒你一次，并保留这段录音。

## 工作原理

**检测。** CallTap 大约每秒查看一次哪些进程在用麦克风、哪些在播放声音。当 CallTap 以外的某个应用在用麦克风，且通话目录里的某个应用处于通话状态持续 1.5 秒，就开始录音：

- 通话和会议应用（FaceTime、Zoom、Teams……）只要占用麦克风就算，因为全员静音的会议可能没有任何声音输出。
- 带语音消息或语音输入的聊天应用（微信、WhatsApp、Telegram、飞书/Lark、钉钉）必须同时在出声才算，所以发语音消息不会触发录音。
- 浏览器自己的音频进程同时占用麦克风和出声持续 3 秒才算；若浏览器报告了活跃的 WebRTC 连接则更快。
- 不在目录里的应用永远不会触发录音。可在 设置 › 应用 中自行添加。

应用不再使用麦克风也不再出声 6 秒后停止录音。短于 20 秒的录音会移到废纸篓。

**开始方式**（设置 › 通用）。*录音并询问*（默认）：立即开始录音，不丢开头；同时弹出小面板，可选 **保留**、**不录音** 或 **此应用永不录音**；5 秒内不回答即保留。*自动录音*：不询问直接录。*仅显示提示*：在面板或菜单里点 **录音** 之前什么都不录。

**通话之后。** 每次通话在你的资料库里有一个文件夹（默认 `~/Documents/CallTap`，可在设置中更改）：

```
2026-12-03 1403 Zoom/
├── remote.m4a      对方
├── mic.m4a         你
├── session.json    时间、设备、检测详情、各步骤结果
├── transcript.md   我 / 对方，按时间交错
├── transcript.json 同上，带精确时间（资料库用）
└── summary.md      标题、要点、待办事项
```

录音时写 CAF（Mac 崩溃也不会丢），通话结束后转成 AAC。转写和摘要在后台进行，有新通话在录时自动暂停。旧文件一律移到废纸篓，从不直接删除。

**会后钩子。** 设置 › 钩子脚本 可以在每次会话结束后运行你自己的一个脚本，用来把逐字稿归档到别处或通知其他工具。脚本在会话文件夹中运行，标准输入是 `session.json`，环境变量有 `CALLTAP_SESSION_DIR`、`CALLTAP_SESSION_ID` 和 `CALLTAP_EVENT=session.finished`。

**命令行工具。** 应用包里带有一个调试工具：

```sh
/Applications/CallTap.app/Contents/Helpers/calltap list      # 当前在用音频的进程
/Applications/CallTap.app/Contents/Helpers/calltap catalog   # 内置的通话应用目录
```

## 已知限制

- **浏览器会被整体录下。** tap 一个浏览器会录下所有正在出声的标签页，而不只是会议那一页。通话时请暂停其他标签页。
- **Firefox** 的检测和录音尚未验证。
- **转写多数语言需要 macOS 26。** 在 macOS 14.4–15 上只支持已安装设备端听写模型的语言（通常是英语）。没有自动语种识别：请在 设置 › 转写 里选择语言，更改之前录的会话可在资料库里点 **重新转写**。
- **每一侧只有一个说话人标签。** 对方有多人时都标为“对方”。
- **征得同意是你的责任。** 各国各州的录音法律不同，有些要求通话各方都同意。请阅读 [docs/CONSENT.md](docs/CONSENT.md)（英文）。CallTap 不会向对方发出任何提示。

## 隐私

没有账号、没有统计分析、没有云服务。唯一的网络流量是你主动开启的更新检查，以及你点“下载”后由 macOS 从 Apple 下载语音模型。见 [docs/PRIVACY.md](docs/PRIVACY.md)（英文）。

## 从源码构建

```sh
git clone https://github.com/tinkpa/calltap.git && cd calltap
swift test
Packaging/build-app.sh --dev --install    # ~/Applications/CallTap Dev.app，ad-hoc 签名
```

ad-hoc 签名的构建每次都是新身份，macOS 每次都会重新请求权限；[docs/SIGNING.md](docs/SIGNING.md) 介绍了如何用本地证书给开发版签名。代码结构和如何报告检测问题见 [CONTRIBUTING.md](docs/CONTRIBUTING.md)。

## 文档（英文）

- [安装与排错](docs/INSTALL.md)
- [隐私](docs/PRIVACY.md)
- [录音同意](docs/CONSENT.md)
- [签名与发布](docs/SIGNING.md)
- [参与贡献](docs/CONTRIBUTING.md)
- [第三方软件](docs/THIRD_PARTY.md)
- [架构](docs/ARCHITECTURE.md)
