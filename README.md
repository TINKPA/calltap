# calltap — 进程级通话录音

在打电话的这台 Mac 上,把通话**对方的声音**和**自己的麦克风**分两轨录下来,供逐字稿 / 存档。
Core Audio 进程 tap 录对方(进程输出),AVAudioEngine 录本机麦;本地看板自动起停、可试听。常驻后台。

> 代码仓(本文件)在 `~/Developer/calltap` + GitHub(`TINKPA/calltap`,私有)。
> 系统的"家"在 `~/Documents/20_Areas/Call_Recording/`(PARA Area);录音是 user data,
> 存那儿的 `recordings/`(iCloud)。本仓用 `code` 软链挂在那个 Area 下。

## 组成

| 件 | 文件 | 说明 |
|----|------|------|
| 引擎 | `calltap.swift` → 编译出 `calltap` | `list` / `record <app>` / `watch <app>`;tap 对方输出 + 录本机麦,分轨 `remote.caf`/`mic.caf` |
| 看板 | `calltap_dash.py` | 本地 web <http://127.0.0.1:7788>,轮询 `calltap list` 自动判断通话起止、起停录音 |
| 常驻 | `com.danieltang.calltap-dash.plist` | 模板;实体在 `~/Library/LaunchAgents/`。开机自启 + KeepAlive + 起来即监听 |

二进制 `calltap` 不进 git(`.gitignore`),用 `swiftc` 现编;看板用 `__file__` 定位同目录的二进制。
录音写到 `~/CallTap`(该路径是软链 → Area 的 `recordings/`,所以引擎里写死 `~/CallTap` 也落在 iCloud)。

**压缩**:引擎录的是 48 kHz Float32 CAF(一小时两路约 2.8 GB)。看板后台每 60 秒扫一遍,
`.caf` 静止满 2 分钟(已收尾)的目录转成 AAC `remote.m4a`(双声道 96k)/ `mic.m4a`(单声道 64k),
约 70 MB/小时;ffprobe 核对时长一致后 `.caf` 挪进废纸篓(`<目录>__<轨>.caf`),失败则保留 caf 并记日志。
看板读取优先 `.m4a`,没有再用 `.caf`。

## 检测规则

- **起录** = 有进程占麦 **且** 有白名单通话 app(`COMMS`:FaceTime/avconferenced、微信/xinWeChat、Zoom…)在出声。
- **只录白名单 app**(`chosen = comms`),不"见声就录"。
- 白名单 app 占麦**或**出声即算在通话(FaceTime 通话时 OUT 常是 `-`、会议全员静音时也没 OUT);但微信等有语音输入/语音消息的聊天 app(`NEED_OUT`)必须在**出声**才起录,只占麦不算(11-06~11-21 因语音输入误录 32 段空"通话")。
- tap 目标:FaceTime=`avconferenced`、微信=`xinWeChat`、Zoom=`us.zoom.xos`(实测均有效)。
- `mic` 轨在切耳机/内置设备时自动重连续录(监听 `AVAudioEngineConfigurationChange` + 写入心跳重试);`remote` 轨不受设备切换影响。

## 操作

```bash
# 状态 / 日志
curl -s http://127.0.0.1:7788/api/state
tail -f ~/Library/Logs/calltap-dash.log

# 改代码后重编(注意:重编变签名,可能要重授 TCC)
cd ~/Developer/calltap && swiftc -O calltap.swift -o calltap

# 重启常驻(KeepAlive 下 pkill 会被拉起,要走 launchctl)
launchctl bootout   gui/$(id -u)/com.danieltang.calltap-dash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.danieltang.calltap-dash.plist
```

## 坑

- **裸二进制 TCC**:`calltap` 是 adhoc/linker-signed,每次 `swiftc` 重编 cdhash 变,"系统音频录制/麦克风"授权会失效,下一通需重授(录到静音即此)。根治:打包成带稳定自签名的 .app。
- **端口占用**:手动起过 `calltap_dash.py` 占着 7788 时,launchd 这份会 `Address already in use` 崩溃重启;重启前 `lsof -nP -iTCP:7788 -sTCP:LISTEN` 查清。
- **新机部署**:clone 本仓 → `swiftc` 编译 → 建 `~/CallTap` 软链指向 Area 的 `recordings/` → 装 LaunchAgent。
- 删文件一律 `mv ~/.Trash/`,不用 `rm`。

## 待办

- 接转写:录完把两轨送 Seed-ASR(`speech-to-text` skill),天然分"我/对方",按时间轴合成逐字稿,落进 Life_Logging。
- (可选)打包签名 .app 根治 TCC;实时电平条(需 calltap 周期输出 RMS)。
