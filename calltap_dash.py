#!/usr/bin/env python3
# calltap_dash.py — calltap 本地调试看板(统一检测规则)
#
# 统一规则,不分应用:
#   起录 = 有任何进程在占麦克风(排除我们自己的录音进程) 且 有非系统 app 在出声
#          → 麦克风这道闸把"通话"和"单纯放视频/音乐"分开(放视频不占麦)
#   录哪个 = 此刻在出声(OUT=yes)的那个 app(FaceTime=avconferenced、微信=xinWeChat…)
#   续录 = 只要所录 app 还在出声就继续;它停止出声 IDLE_LIMIT 秒后收尾
#          → 用 app 自己的输出续录,通话中静音/半双工不会把录音拆段
#   提示音 = OUT 一闪但不占麦 → 被麦克风闸挡住,不会误录
#   python3 calltap_dash.py   然后开 http://127.0.0.1:7788
import os, json, glob, time, signal, subprocess, threading, re, pty
import http.server, socketserver, urllib.parse, shutil

HOME     = os.path.expanduser("~")
HERE     = os.path.dirname(os.path.abspath(__file__))   # 二进制与本脚本同目录(随 Area 走,搬家不用改)
CALLTAP  = os.path.join(HERE, "calltap")
REC_ROOT = os.path.join(HOME, "CallTap")                # user data;~/CallTap 软链→ 20_Areas/Call_Recording/recordings(iCloud)
PORT     = int(os.environ.get("CALLTAP_PORT", "7788"))
FFMPEG   = shutil.which("ffmpeg") or "ffmpeg"
AFINFO   = shutil.which("afinfo") or "afinfo"
FFPROBE  = shutil.which("ffprobe") or "ffprobe"

START_CONFIRM = 1.5    # 起录前,条件需持续这么多秒(滤瞬时抖动)
IDLE_LIMIT    = 6.0    # 所录 app 停止出声这么多秒后收尾

# 误录闸(2026-11-25):屏幕共享(Screen Sharing.app 高性能模式)的音频走 avconferenced,
# 一开就占麦,看起来跟 FaceTime 一模一样 → 11-24 晚到 11-25 午误录 4 段/约 25 GB(对方声道全程数字静音)。
# 判据:对方声道从起录起一直是纯静音 → 不是通话。calltap 每秒报 "LEVEL remote=.. mic=..";
SOUND_DB        = -80.0   # 对方声道峰值高于这个才算"有声音"(数字静音报 -120)
NO_REMOTE_SS    = 90      # 屏幕共享开着且录的是 avconferenced:对方一直没声音这么多秒 → 停录并丢弃
REMOTE_GONE_SS  = 600     # 屏幕共享开着、对方有过声音后又连续这么多秒没声音 → 通话早结束、是屏幕共享在占麦,停录(保留)
# 没开屏幕共享时一律不按"对方没声音"停录/丢弃:Zoom 里别人全静音、你一个人讲很久是正常的
# (11-24 那场就是),丢了就丢了你自己的声音。
TRASH           = os.path.join(HOME, ".Trash")

# 压缩(2026-11-25):calltap 录的是 48 kHz Float32 CAF,一小时两路约 2.8 GB(11-25 共 86 段 31 GB)。
# 录完满 SETTLE 秒后台转 AAC m4a(约 70 MB/小时),时长核对一致后 CAF 挪进废纸篓(不 rm)。
# 对方声道保留双声道(有的 app 会送立体声);麦克风单声道(早期内置麦阵列录成 3 声道,一并混成单声道)。
COMPRESS = [("remote", ["-ac", "2", "-b:a", "96k"]),
            ("mic",    ["-ac", "1", "-b:a", "64k"])]
SETTLE   = 120    # .caf 最后一次写入后等这么多秒才压(确认已收尾)
CAF_HDR  = 4096   # 只有文件头、0 字节音频的空 caf(微信 tap 没拿到数据时)= 这么大,不压
_compress_failed = set()   # 压缩失败过的 caf,本次运行不再重试(否则每分钟刷一遍日志)

# 纯系统/基础音频进程:它们出声不算"通话 app",从 tap 目标里排除(不是分应用规则,
# 只是一张"这些肯定不是通话对象"的共用黑名单)。注意不排除 avconferenced(=FaceTime)。
INFRA = ["mediaremoted", "audiomxd", "systemsoundserverd", "controlcenter", "powerchime",
         "coreaudiod", "cloudpaird", "universalaccessd", "continuitycaptureagent",
         "webkit.gpu", "mediaanalysisd", "corespeech", "assistantd", "siri",
         "telephonyutilities", "notificationcenter", "heard", "mobilesms", "quicklook"]
# 多个 app 同时在出声时(例如通话+音乐),优先挑像通话的那个;匹配不到就录任意在出声的。
COMMS = ["avconferenced", "facetime", "wechat", "xinwechat", "tencent", "meeting",
         "zoom", "webex", "teams", "skype", "telegram", "discord", "callservices",
         "whatsapp", "feishu", "lark", "dingtalk"]
# bundle / 名字 → 友好显示名
FRIENDLY = {
    "com.apple.avconferenced": "FaceTime", "avconferenced": "FaceTime",
    "com.tencent.xinWeChat": "微信",        "xinWeChat": "微信",
    "com.tencent.meeting": "腾讯会议",       "meeting": "腾讯会议",
    "us.zoom.xos": "Zoom", "us.zoom.caphost": "Zoom", "caphost": "Zoom",
}

def split_label(label):
    if "  (" in label:
        b, n = label.split("  (", 1)
        return b.strip(), n.rstrip(")").strip()
    return label.strip(), ""

def friendly(label):
    b, n = split_label(label)
    return FRIENDLY.get(b) or FRIENDLY.get(n) or n or b or "?"

def query_of(label):
    b, n = split_label(label)
    return b if ("." in b) else (n or b)      # 优先用 bundle id(唯一),否则用名字

def is_infra(label):
    low = label.lower()
    return any(k in low for k in INFRA)

def is_comms(label):
    low = label.lower()
    return any(k in low for k in COMMS)

# ---------- 读 calltap list ----------
_LINE = re.compile(r"^(\d+)\s+(yes|-)\s+(yes|-)\s+(.*)$")
def calltap_list():
    out = subprocess.run([CALLTAP, "list"], capture_output=True, text=True, timeout=10).stdout
    res = []
    for ln in out.splitlines():
        m = _LINE.match(ln)
        if m:
            res.append({"pid": int(m.group(1)), "mic": m.group(2) == "yes",
                        "out": m.group(3) == "yes", "label": m.group(4)})
    return res

_LEVEL   = re.compile(r"^LEVEL remote=(-?[\d.]+) mic=(-?[\d.]+)")
_STARTED = re.compile(r"开始录音 → (.+)$")

# 有"语音输入/按住说话/语音消息"的聊天 app:它们占麦不一定在通话,必须在出声(OUT)才起录。
# 会议类(Zoom/腾讯会议/Teams…)和 FaceTime 不在此列:占麦就是在开会,全员静音时也没有 OUT,
# 只认 OUT 会漏掉开头(11-24 那场 Zoom 对方大半程静音)。
NEED_OUT = ["xinwechat", "wechat", "telegram", "whatsapp", "feishu", "lark", "dingtalk"]

def mic_only_ok(label):
    l = label.lower()
    return not any(k in l for k in NEED_OUT)

def screen_sharing_on():
    try:
        return subprocess.run(["pgrep", "-x", "Screen Sharing"], capture_output=True).returncode == 0
    except Exception:
        return False

def trash_when_done(rec, logfn):
    """等 calltap 收尾退出后,把这段误录挪进废纸篓(不 rm,可从废纸篓找回)。"""
    def run():
        try:
            rec.proc.wait(timeout=30)
        except Exception:
            pass
        d = rec.dir
        if not d or not os.path.isdir(d):
            logfn("[dash] 误录目录找不到,未丢弃: %s" % d); return
        dst = os.path.join(TRASH, os.path.basename(d))
        try:
            shutil.move(d, dst)
            logfn("[dash] 误录已移到废纸篓: %s" % os.path.basename(d))
        except Exception as e:
            logfn("[dash] 移废纸篓失败: %s" % e)
    threading.Thread(target=run, daemon=True).start()

def _probe_dur(path):
    try:
        out = subprocess.run([FFPROBE, "-v", "error", "-show_entries", "format=duration",
                              "-of", "default=nw=1:nk=1", path],
                             capture_output=True, text=True, timeout=60).stdout.strip()
        return float(out)
    except Exception:
        return None

def track_file(d, track):
    """这一路的录音文件:压过的 m4a 优先,没压的 caf。"""
    for ext in (".m4a", ".caf"):
        f = os.path.join(d, track + ext)
        if os.path.exists(f):
            return f
    return os.path.join(d, track + ".caf")

def compress_dir(d, logfn):
    """把 d 里的 remote.caf / mic.caf 转 m4a;核对时长后 caf 进废纸篓。返回省下的字节数。"""
    saved = 0
    dst_m = os.stat(d).st_mtime            # 列表按目录 mtime 排序,压完还原,顺序不乱
    for track, opts in COMPRESS:
        src = os.path.join(d, track + ".caf")
        if not os.path.exists(src):
            continue
        dst = os.path.join(d, track + ".m4a")
        tmp = os.path.join(d, "." + track + ".tmp.m4a")
        if os.path.getsize(src) <= CAF_HDR or src in _compress_failed:
            continue
        r = subprocess.run([FFMPEG, "-hide_banner", "-nostats", "-y", "-i", src, "-c:a", "aac", *opts,
                            "-movflags", "+faststart", tmp], capture_output=True, text=True)
        a, b = _probe_dur(src), _probe_dur(tmp)
        if r.returncode != 0 or a is None or b is None or abs(a - b) > max(0.5, a * 0.001):
            logfn("[dash] 压缩失败,保留 caf: %s/%s (rc=%s, %s vs %s 秒)"
                  % (os.path.basename(d), track, r.returncode, a, b))
            _compress_failed.add(src)
            if os.path.exists(tmp):
                shutil.move(tmp, os.path.join(TRASH, "%s__%s.failed.m4a" % (os.path.basename(d), track)))
            continue
        st = os.stat(src)
        os.replace(tmp, dst)
        os.utime(dst, (st.st_atime, st.st_mtime))
        saved += st.st_size - os.path.getsize(dst)
        shutil.move(src, os.path.join(TRASH, "%s__%s.caf" % (os.path.basename(d), track)))
    try:
        os.utime(d, (time.time(), dst_m))
    except OSError:
        pass
    return saved

def compress_pending(logfn, skip=None):
    """扫一遍 REC_ROOT,把已收尾(caf 静止满 SETTLE 秒)且不在录的目录压掉。"""
    now = time.time()
    for d in sorted(glob.glob(os.path.join(REC_ROOT, "*"))):
        if not os.path.isdir(d) or (skip and os.path.realpath(d) == os.path.realpath(skip)):
            continue
        cafs = [f for f in (os.path.join(d, t + ".caf") for t, _ in COMPRESS)
                if os.path.exists(f) and os.path.getsize(f) > CAF_HDR and f not in _compress_failed]
        if not cafs or any(now - os.path.getmtime(f) < SETTLE for f in cafs):
            continue
        saved = compress_dir(d, logfn)
        if saved:
            logfn("[dash] 已压缩 %s,省 %.0f MB" % (os.path.basename(d), saved / 1e6))

def compressor_loop(logfn):
    while True:
        try:
            r = sup.rec
            compress_pending(logfn, skip=(r.dir if r and r.running() else None))
        except Exception as e:
            logfn("[dash] 压缩扫描出错: %s" % e)
        time.sleep(60)

# ---------- 录音子进程 ----------
class Rec:
    def __init__(self, query, label, logfn):
        self.query = query
        self.label = label
        master, slave = pty.openpty()
        self.master = master
        self.proc = subprocess.Popen([CALLTAP, "record", query],
                                     stdout=slave, stderr=slave, stdin=slave, close_fds=True)
        os.close(slave)
        self.start_t = time.time()
        self.dir = None              # calltap 打印"开始录音 → <dir>"后填上
        self.got_level = False       # 收到过 LEVEL 行(旧二进制没有,则不启用误录闸)
        self.ever_remote = False     # 对方声道出现过声音
        self.last_remote = self.start_t
        self.remote_db = self.mic_db = None
        logfn("[dash] 通话开始 → 起录 %s (record %s, pid %d)" % (label, query, self.proc.pid))
        threading.Thread(target=self._read, args=(logfn,), daemon=True).start()

    def _read(self, logfn):
        buf = b""
        while True:
            try:
                data = os.read(self.master, 1024)
            except OSError:
                break
            if not data:
                break
            buf += data
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                s = line.decode("utf-8", "replace").rstrip("\r")
                m = _LEVEL.match(s)
                if m:                       # 每秒一行,不进日志
                    self.remote_db, self.mic_db = float(m.group(1)), float(m.group(2))
                    self.got_level = True
                    if self.remote_db > SOUND_DB:
                        self.ever_remote = True
                        self.last_remote = time.time()
                    continue
                d = _STARTED.search(s)
                if d:
                    self.dir = d.group(1).strip()
                if s.strip():
                    logfn("[%s] %s" % (self.label, s))

    def running(self):
        return self.proc.poll() is None

    def stop(self):
        if self.running():
            try:
                self.proc.send_signal(signal.SIGINT)
            except Exception:
                pass

# ---------- 监听总管(单通话,统一规则)----------
class Supervisor:
    def __init__(self):
        self.enabled = False
        self.rec = None
        self.active_since = None     # 起录条件开始满足的时刻
        self.idle_since = None       # 所录 app 停止出声的时刻
        self.suppress = None         # 被误录闸停掉的 app(query):它松开麦/停声之前不再起录
        self.snapshot = {"mic_hot": False, "out_apps": [], "chosen": None}
        self.log = []
        self.lock = threading.Lock()
        self.thread = None

    def _log(self, s):
        with self.lock:
            self.log.append("%s  %s" % (time.strftime("%H:%M:%S"), s))
            if len(self.log) > 400:
                self.log = self.log[-400:]

    def tail(self, n=140):
        with self.lock:
            return self.log[-n:]

    def start(self):
        if self.enabled:
            return
        if not os.path.exists(CALLTAP):
            self._log("[dash] 找不到 calltap 二进制: %s" % CALLTAP); return
        self.enabled = True
        self.thread = threading.Thread(target=self._loop, daemon=True)
        self.thread.start()
        self._log("[dash] 监听开启(占麦即录,自动 tap 在出声的 app)")

    def stop(self):
        self.enabled = False
        if self.rec and self.rec.running():
            self.rec.stop()
        self.rec = None
        self.active_since = self.idle_since = None
        self.snapshot = {"mic_hot": False, "out_apps": [], "chosen": None}
        self._log("[dash] 监听停止")

    def _loop(self):
        while self.enabled:
            try:
                procs = calltap_list()
            except Exception:
                procs = []
            now = time.time()
            ours = {self.rec.proc.pid} if (self.rec and self.rec.running()) else set()

            # 麦克风这道闸:任何进程占麦(排除我们自己的录音进程)
            mic_hot = any(p["mic"] and p["pid"] not in ours for p in procs)
            # 只录白名单通话 app(COMMS),且该 app 自己在占麦或出声任一:
            #   FaceTime=avconferenced 通话时占麦但 OUT 常是 '-'(靠 MIC 认);
            #   微信/Zoom 无 helper 占麦,靠主进程 OUT 认。
            # 配合下面的 mic_hot 闸(全局有人占麦),挡掉"通话 app 只响个提示音"的误触发。
            # 不收 cands=任意出声 app,否则 Chrome/Infuse 放视频时别处占麦就被误录(见 2026-11-01)。
            # 微信等聊天 app(NEED_OUT)只占麦不算:语音输入/按住说话也占麦但不出声,
            # 11-06~11-21 因此误录 32 段 6~57 秒、对方声道全空的"通话"。微信真通话时主进程会出声。
            comms = [p for p in procs if is_comms(p["label"])
                     and (p["out"] or (p["mic"] and mic_only_ok(p["label"])))
                     and p["pid"] not in ours and not is_infra(p["label"])]
            chosen = comms
            chosen_p = chosen[0] if chosen else None

            self.snapshot = {
                "mic_hot": mic_hot,
                "out_apps": [friendly(p["label"]) for p in chosen],
                "chosen": friendly(chosen_p["label"]) if chosen_p else None,
            }

            if self.rec and self.rec.running() and self._false_alarm(now):
                pass
            elif self.rec and self.rec.running():
                # 续录:所录 app 还在占麦或出声任一就继续(FaceTime 靠 MIC,别只看 OUT)
                still = any(self.rec.query.lower() in p["label"].lower() and (p["out"] or p["mic"])
                            for p in procs if p["pid"] not in ours)
                if still:
                    self.idle_since = None
                else:
                    if self.idle_since is None:
                        self.idle_since = now
                    elif now - self.idle_since >= IDLE_LIMIT:
                        self.rec.stop()
                        self._log("[dash] 通话结束 → 收尾 %s" % self.rec.label)
                        self.rec = None
                        self.idle_since = None
            else:
                self.rec = None
                if self.suppress:
                    mine = [p for p in procs if self.suppress.lower() in p["label"].lower()]
                    if any(p["out"] for p in mine):
                        # 那个 app 开始出声了(例如屏幕共享还开着时真来了个 FaceTime)→ 解除,照常起录
                        self._log("[dash] %s 开始出声,解除误录屏蔽" % self.suppress)
                        self.suppress = None
                    elif any(p["mic"] for p in mine):
                        chosen_p = None          # 还是那次误录的源头,只占麦不出声,不再起录
                    else:
                        self._log("[dash] %s 已松开麦克风,恢复监听" % self.suppress)
                        self.suppress = None
                if mic_hot and chosen_p:
                    if self.active_since is None:
                        self.active_since = now
                    elif now - self.active_since >= START_CONFIRM:
                        q = query_of(chosen_p["label"])
                        try:
                            self.rec = Rec(q, friendly(chosen_p["label"]), self._log)
                        except Exception as e:
                            self._log("[dash] 起录失败: %s" % e)
                        self.active_since = None
                else:
                    self.active_since = None
            time.sleep(1.2)

    def _false_alarm(self, now):
        """误录闸:对方声道长时间纯静音 → 停录;从没出过声的整段丢进废纸篓。返回是否已处理。"""
        r = self.rec
        if not r.got_level:
            return False
        silent = now - r.last_remote
        if silent < NO_REMOTE_SS:
            return False                 # 便宜的早退,省得每轮都 pgrep
        if not ("avconferenced" in r.query.lower() and screen_sharing_on()):
            return False
        if not r.ever_remote:
            self._log("[dash] 误录:屏幕共享开着,对方 %d 秒一直没声音 → 停录并丢弃 %s" % (int(silent), r.label))
            r.stop()
            trash_when_done(r, self._log)
        elif silent >= REMOTE_GONE_SS:
            self._log("[dash] 对方已 %d 分钟没声音,通话应已结束 → 收尾 %s(保留)" % (int(silent // 60), r.label))
            r.stop()
        else:
            return False
        self.suppress = r.query
        self.rec = None
        self.idle_since = None
        return True

    def recording(self):
        return self.rec is not None and self.rec.running()

sup = Supervisor()
_meta_cache = {}

# ---------- 音频读数 ----------
def _levels(path):
    try:
        out = subprocess.run([FFMPEG, "-hide_banner", "-nostats", "-i", path,
                              "-af", "volumedetect", "-f", "null", "/dev/null"],
                             capture_output=True, text=True, timeout=40).stderr
        mean = re.search(r"mean_volume:\s*(-?[\d.]+)", out)
        mx   = re.search(r"max_volume:\s*(-?[\d.]+)", out)
        return (float(mean.group(1)) if mean else None,
                float(mx.group(1)) if mx else None)
    except Exception:
        return (None, None)

def _duration(path):
    try:
        out = subprocess.run([AFINFO, path], capture_output=True, text=True, timeout=15).stdout
        m = re.search(r"estimated duration:\s*([\d.]+)", out)
        return float(m.group(1)) if m else None
    except Exception:
        return None

def _app_of(name):
    prefix = name.split("-", 1)[0]
    return FRIENDLY.get(prefix, prefix)

def session_meta(d):
    remote = track_file(d, "remote")
    mic    = track_file(d, "mic")
    name   = os.path.basename(d)
    if os.path.exists(remote) and (time.time() - os.path.getmtime(remote) < 3):
        return {"name": name, "app": _app_of(name), "dir": d, "dur": None,
                "remote_mean": None, "remote_max": None,
                "mic_mean": None, "mic_max": None, "status": "录音中"}
    try:
        st = os.stat(remote); sig = (st.st_mtime, st.st_size)
    except OSError:
        sig = None
    cached = _meta_cache.get(d)
    if cached and cached.get("_sig") == sig:
        return cached
    has_remote = os.path.exists(remote) and os.path.getsize(remote) > 0
    dur = _duration(remote) if has_remote else None
    rmean, rmax = _levels(remote) if has_remote else (None, None)
    mmean, mmax = _levels(mic) if (os.path.exists(mic) and os.path.getsize(mic) > 0) else (None, None)
    if not has_remote:
        status = "错误"
    elif rmax is None:
        status = "?"
    elif rmax < -45:
        status = "静音?"
    elif rmean is not None and rmean < -45:
        status = "低"
    else:
        status = "ok"
    meta = {"_sig": sig, "name": name, "app": _app_of(name), "dir": d, "dur": dur,
            "remote_mean": rmean, "remote_max": rmax,
            "mic_mean": mmean, "mic_max": mmax, "status": status}
    _meta_cache[d] = meta
    return meta

def list_sessions():
    ds = sorted([p for p in glob.glob(os.path.join(REC_ROOT, "*")) if os.path.isdir(p)],
                key=lambda p: os.path.getmtime(p), reverse=True)
    return [{k: v for k, v in session_meta(d).items() if not k.startswith("_")} for d in ds]

# ---------- HTTP ----------
PAGE = r"""<!doctype html><html lang="zh"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>calltap 看板</title>
<style>
:root{--bg:#0f1115;--card:#1a1d24;--line:#2a2f3a;--fg:#e6e8ec;--dim:#8a909c;
      --ok:#3ecf8e;--warn:#f0b64b;--bad:#ef5b5b;--rec:#ef5b5b;--idle:#3ecf8e;--off:#5a616e;--acc:#5b8def}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 -apple-system,"PingFang SC",system-ui,sans-serif}
.wrap{max-width:880px;margin:0 auto;padding:16px}
h1{font-size:18px;margin:4px 0 14px;font-weight:650}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:16px;margin-bottom:14px}
.row{display:flex;align-items:center;gap:12px;flex-wrap:wrap}
.top{justify-content:space-between}
.dot{width:12px;height:12px;border-radius:50%;background:var(--off);flex:0 0 auto}
.dot.rec{background:var(--rec);animation:p 1s infinite}
.dot.idle{background:var(--idle)}
@keyframes p{0%,100%{opacity:1}50%{opacity:.25}}
.stxt{font-size:16px;font-weight:600}
.sub{color:var(--dim);font-size:13px}
button{font:inherit;border:1px solid var(--line);background:#222733;color:var(--fg);
       padding:8px 16px;border-radius:9px;cursor:pointer}
button:hover{border-color:var(--acc)}
button.primary{background:var(--acc);border-color:var(--acc);color:#fff}
button.danger{background:#3a2326;border-color:#5a2f33;color:#ffb4b4}
button:disabled{opacity:.4;cursor:default}
.probe{margin-top:12px;display:flex;gap:18px;flex-wrap:wrap;font-size:13px;
       padding:10px 12px;background:#12151b;border:1px solid var(--line);border-radius:9px}
.probe b{font-weight:600}
.k{color:var(--dim)} .on{color:var(--rec);font-weight:600} .offc{color:var(--dim)}
table{width:100%;border-collapse:collapse;font-size:14px}
th,td{text-align:left;padding:8px 10px;border-bottom:1px solid var(--line);vertical-align:middle}
th{color:var(--dim);font-weight:500;font-size:12px}
.tag{display:inline-block;padding:2px 9px;border-radius:999px;font-size:12px;font-weight:600;white-space:nowrap}
.tag.ok{background:#17382b;color:var(--ok)} .tag.low{background:#3a3016;color:var(--warn)}
.tag.bad{background:#3a1e1e;color:var(--bad)} .tag.rec{background:#3a1e1e;color:var(--rec)}
.tag.q{background:#2a2f3a;color:var(--dim)}
.mini{background:none;border:1px solid var(--line);padding:4px 10px;font-size:13px;border-radius:7px}
.lv{color:var(--dim);font-variant-numeric:tabular-nums;font-size:13px;white-space:nowrap}
audio{height:30px;max-width:260px;vertical-align:middle}
#log{background:#0b0d11;border:1px solid var(--line);border-radius:10px;padding:12px;
     font:12px/1.5 ui-monospace,Menlo,monospace;color:#b9c0cc;height:240px;overflow:auto;white-space:pre-wrap}
.empty{color:var(--dim);padding:10px 0}
.tbl-wrap{overflow-x:auto}
</style></head><body><div class="wrap">
<h1>calltap 看板 · 统一检测</h1>

<div class="card">
  <div class="row top">
    <div class="row"><span class="dot" id="dot"></span>
      <div><div class="stxt" id="stxt">…</div><div class="sub" id="ssub"></div></div></div>
    <div><button class="primary" id="bstart" onclick="listen(1)">启动监听</button>
         <button class="danger"  id="bstop"  onclick="listen(0)">停止</button></div>
  </div>
  <div class="probe" id="probe">
    <span><span class="k">麦克风</span> <b id="pmic">—</b></span>
    <span><span class="k">在出声</span> <b id="pout">—</b></span>
    <span><span class="k">结论</span> <b id="pres">—</b></span>
  </div>
</div>

<div class="card"><div class="tbl-wrap">
  <table><thead><tr><th>应用</th><th>通话</th><th>时长</th><th>状态</th><th>对方电平</th><th>我</th><th>试听</th><th></th></tr></thead>
  <tbody id="rows"></tbody></table></div>
  <div class="empty" id="empty" style="display:none">还没有录到通话。启动监听后,来一通电话就会出现在这里。</div>
</div>

<div class="card"><div class="sub" style="margin-bottom:8px">引擎日志</div><div id="log"></div></div>
</div>
<script>
function fmtDur(s){ if(s==null)return "—"; s=Math.round(s); return Math.floor(s/60)+":"+String(s%60).padStart(2,"0"); }
function fmtDb(v){ return v==null? "—" : v.toFixed(0)+" dB"; }
function tag(st){ var c={"ok":"ok","低":"low","静音?":"bad","错误":"bad","录音中":"rec"}[st]||"q"; return '<span class="tag '+c+'">'+st+'</span>'; }
async function listen(on){ await fetch('/api/listen?on='+on,{method:'POST'}); setTimeout(refresh,150); }
async function reveal(n){ await fetch('/api/reveal?name='+encodeURIComponent(n),{method:'POST'}); }
async function refresh(){
  let s; try{ s=await (await fetch('/api/state')).json(); }catch(e){ return; }
  const dot=document.getElementById('dot'), stxt=document.getElementById('stxt'), ssub=document.getElementById('ssub');
  if(!s.engine){ dot.className='dot'; stxt.textContent='已停止'; ssub.textContent='监听未开启'; }
  else if(s.recording){ dot.className='dot rec'; stxt.textContent='● 录音中'; ssub.textContent=s.current||''; }
  else { dot.className='dot idle'; stxt.textContent='监听中 · 待命'; ssub.textContent='占麦 + 有 app 出声即自动录'; }
  document.getElementById('bstart').disabled=s.engine;
  document.getElementById('bstop').disabled=!s.engine;
  const pm=document.getElementById('pmic'), po=document.getElementById('pout'), pr=document.getElementById('pres');
  if(!s.engine){ pm.textContent=po.textContent=pr.textContent='—'; pm.className=po.className=pr.className=''; }
  else{
    pm.textContent=s.mic_hot?'占用中':'空闲'; pm.className=s.mic_hot?'on':'offc';
    po.textContent=s.out_apps&&s.out_apps.length? s.out_apps.join('、'):'—'; po.className=s.out_apps&&s.out_apps.length?'':'offc';
    pr.textContent=s.recording?('录音中 '+(s.current||'')):(s.mic_hot&&s.chosen?('将录 '+s.chosen):'待命');
    pr.className=s.recording?'on':'';
  }
  const rows=document.getElementById('rows'); rows.innerHTML='';
  document.getElementById('empty').style.display=s.sessions.length?'none':'block';
  for(const x of s.sessions){
    const tr=document.createElement('tr');
    const player = x.status==='录音中' ? '<span class="lv">…</span>'
      : '<audio controls preload="metadata" src="/api/audio?track=remote&name='+encodeURIComponent(x.name)+'"></audio>';
    const t = x.name.replace(/^[^-]*-/,'').replace('T',' ').replace(/-/g,':').replace(/Z$/,'');
    tr.innerHTML='<td>'+x.app+'</td><td style="font-variant-numeric:tabular-nums">'+t+'</td>'+
      '<td>'+fmtDur(x.dur)+'</td><td>'+tag(x.status)+'</td>'+
      '<td class="lv">'+fmtDb(x.remote_mean)+' / '+fmtDb(x.remote_max)+'</td>'+
      '<td class="lv">'+fmtDb(x.mic_mean)+'</td><td>'+player+'</td>'+
      '<td><button class="mini" onclick="reveal(\''+x.name+'\')">Finder</button></td>';
    rows.appendChild(tr);
  }
  const log=document.getElementById('log'); const atBottom=log.scrollTop+log.clientHeight>=log.scrollHeight-8;
  log.textContent=s.log.join('\n'); if(atBottom) log.scrollTop=log.scrollHeight;
}
refresh(); setInterval(refresh,1000);
</script></body></html>"""

class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send(self, code, body, ctype="application/json; charset=utf-8"):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *a):
        pass

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path == "/":
            self._send(200, PAGE, "text/html; charset=utf-8")
        elif u.path == "/api/state":
            snap = sup.snapshot
            self._send(200, json.dumps({
                "engine": sup.enabled, "recording": sup.recording(),
                "current": sup.rec.label if sup.recording() else None,
                "mic_hot": snap["mic_hot"], "out_apps": snap["out_apps"], "chosen": snap["chosen"],
                "log": sup.tail(), "sessions": list_sessions()
            }, ensure_ascii=False))
        elif u.path == "/api/audio":
            self._audio(q)
        else:
            self._send(404, '{"err":"not found"}')

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path == "/api/listen":
            (sup.start if q.get("on", ["1"])[0] == "1" else sup.stop)()
            self._send(200, '{"ok":true}')
        elif u.path == "/api/reveal":
            d = os.path.join(REC_ROOT, os.path.basename(q.get("name", [""])[0]))
            if os.path.isdir(d):
                subprocess.Popen(["open", "-R", track_file(d, "remote")])
            self._send(200, '{"ok":true}')
        else:
            self._send(404, '{"err":"not found"}')

    def _audio(self, q):
        name  = os.path.basename(q.get("name", [""])[0])
        track = "mic" if q.get("track", ["remote"])[0] == "mic" else "remote"
        d = os.path.join(REC_ROOT, name)
        src = track_file(d, track)
        if not os.path.exists(src):
            self._send(404, '{"err":"no file"}'); return
        out = os.path.join(d, ".dash_%s_fs.m4a" % track)
        if (not os.path.exists(out)) or os.path.getmtime(out) < os.path.getmtime(src):
            subprocess.run([FFMPEG, "-hide_banner", "-y", "-i", src,
                            "-af", "loudnorm=I=-16:TP=-1.5", "-c:a", "aac", "-b:a", "160k",
                            "-movflags", "+faststart", out], capture_output=True)
        try:
            with open(out, "rb") as f:
                data = f.read()
        except OSError:
            self._send(404, '{"err":"read"}'); return
        self._send_media(data, "audio/mp4")

    def _send_media(self, data, ctype):
        total = len(data)
        rng = self.headers.get("Range")
        if rng and rng.startswith("bytes="):
            try:
                s, e = rng[6:].split("-", 1)
                start = int(s) if s else 0
                end = int(e) if e else total - 1
                end = min(end, total - 1)
                if start > end or start >= total:
                    raise ValueError
            except ValueError:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % total)
                self.send_header("Content-Length", "0")
                self.end_headers(); return
            chunk = data[start:end + 1]
            self.send_response(206)
            self.send_header("Content-Type", ctype)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, total))
            self.send_header("Content-Length", str(len(chunk)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            body = chunk
        else:
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(total))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            body = data
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

if __name__ == "__main__":
    srv = Server(("127.0.0.1", PORT), H)
    print("calltap 看板(统一检测) → http://127.0.0.1:%d" % PORT)
    print("规则: 占麦(排除本录音) + 有非系统 app 出声 → 录那个 app;它停声 %gs 后收尾" % IDLE_LIMIT)
    if os.environ.get("CALLTAP_AUTOSTART") == "1":
        sup.start()
    threading.Thread(target=compressor_loop, args=(lambda m: sup._log(m),), daemon=True).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        sup.stop()
        print("\n看板已退出")
