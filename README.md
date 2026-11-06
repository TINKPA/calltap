# Call Recording(通话录音系统)

进程级通话录音 + 转写能力。在打电话的这台 Mac 上,把通话对方的声音和自己的
麦克风**分两轨**录下来,供逐字稿 / 存档。常驻后台、自动起停,有本地看板。

> PARA 定位:这是一个**持续维护、无 deadline 的个人系统**(不是项目)。
> 代码直接放在本 Area(随 iCloud 备份);录音是运行产物,留本地。

---

## 组成

| 件 | 路径 | 说明 |
|----|------|------|
| 引擎 | `calltap` (由 `calltap.swift` 编译) | Core Audio 进程 tap 录对方输出 + AVAudioEngine 录本机麦;命令 `list` / `record <app>` / `watch <app>` |
| 看板 | `calltap_dash.py` | 本地 web <http://127.0.0.1:7788>,轮询 `calltap list` 自动判断通话起止、起停录音,可试听 |
| 常驻 | `com.danieltang.calltap-dash.plist`(模板在此,实体在 `~/Library/LaunchAgents/`) | 开机自启 + KeepAlive + 起来即监听 |
| 录音 | `~/CallTap/<app>-<时间>/{remote,mic}.caf` | **运行产物,留本地、不进 iCloud、不要删进度** |

二进制与看板脚本**同目录**(看板用 `__file__` 定位),所以整个 Area 搬家不用改代码,
只需改 plist 里的脚本路径。

## 工作原理(检测规则)

- **起录** = 有进程占麦克风 **且** 有**白名单通话 app**(`COMMS`:FaceTime/avconferenced、
  微信/xinWeChat、Zoom、腾讯会议、Teams… )在出声。麦克风这道闸把"通话"和"单纯放视频/音乐"分开。
- **只录白名单 app**(`chosen = comms`)——不再"见声就录"(旧版会把 Chrome 放 Meet、Infuse 放片都误录)。
- **tap 目标**:FaceTime=`avconferenced`、微信=`xinWeChat`、Zoom=`us.zoom.xos`(实测都有效)。
- `remote` 轨走 Core Audio 进程 tap,不受切换输入设备影响;`mic` 轨在切耳机/内置时会自动重连续录。

## 操作

```bash
# 看板状态 / 是否在录
curl -s http://127.0.0.1:7788/api/state

# 看日志
tail -f ~/Library/Logs/calltap-dash.log

# 改了代码后:重编引擎(注意重编会变签名、可能要重授 TCC)
cd ~/Documents/20_Areas/Call_Recording && swiftc -O calltap.swift -o calltap

# 重启常驻(KeepAlive 下直接 pkill 会被拉起,要走 launchctl)
launchctl bootout   gui/$(id -u)/com.danieltang.calltap-dash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.danieltang.calltap-dash.plist
launchctl print     gui/$(id -u)/com.danieltang.calltap-dash | grep -E "state =|pid ="
```

## 坑 / 注意

- **iCloud dataless**:本 Area 在 iCloud 里,若被"优化储存"驱逐成 dataless,开机那下 launchd
  可能拉不起脚本。缓解:Finder 右键本文件夹 →「立即下载 / 保留下载」。
- **裸二进制 TCC**:`calltap` 是 adhoc/linker-signed,每次 `swiftc` 重编 cdhash 都变,
  之前授的"系统音频录制 / 麦克风"权限会失效,下一通电话需重授(录到静音就是这个)。
  要根治得打包成带稳定自签名的 .app。
- **端口占用**:若手动起过一个 `calltap_dash.py` 占着 7788,launchd 这份会
  `Address already in use` 崩溃重启。重启前先 `lsof -nP -iTCP:7788 -sTCP:LISTEN` 确认没别的实例。
- **删文件**:一律 `mv` 到 `~/.Trash/`,不用 `rm`。

## 待办

- 接转写:录完把 `remote.caf` / `mic.caf` 两轨送 Seed-ASR(见 `speech-to-text` skill),
  天然带"我/对方"说话人,按时间轴合成逐字稿,落进 Life_Logging。
- (可选)打包签名 .app,根治重编丢 TCC。
- (可选)实时电平条(需给 calltap 加周期 RMS 输出)。
