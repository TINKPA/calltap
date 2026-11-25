// calltap.swift — macOS 进程级音频录制测试（Core Audio process tap）
// 需要 macOS 14.2+。编译：swiftc -O calltap.swift -o calltap
//
// 用法：
//   ./calltap list                  列出所有有音频对象的进程，以及是否正在用麦克风 / 正在出声
//   ./calltap record <app>          立即录 <app> 的输出（对方声音）+ 你的麦克风，Ctrl-C 结束
//   ./calltap watch <app>           监听 <app>：它一开始用麦克风就自动录，停用 5 秒后自动存盘，循环
//
// <app> 是 bundle id 或进程名的片段，大小写不敏感，例如 FaceTime、avconferenced、xinWeChat、WeChat
// 录音存到 ~/CallTap/<app>-<时间>/remote.caf（对方）和 mic.caf（你）

import Foundation
import CoreAudio
import AudioToolbox
import AVFoundation
import AppKit

struct CallTapError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw CallTapError("\(what) 失败: OSStatus \(status)") }
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func addr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel,
                               mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

func getProp<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: inout T) -> OSStatus {
    var a = addr(sel)
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value)
}

func getString(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
    var a = addr(sel)
    var value: Unmanaged<CFString>? = nil
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let err = withUnsafeMutablePointer(to: &value) { ptr in
        AudioObjectGetPropertyData(obj, &a, 0, nil, &size, ptr)
    }
    guard err == noErr, let v = value else { return nil }
    return v.takeRetainedValue() as String
}

// MARK: - 枚举有音频对象的进程

@available(macOS 14.2, *)
struct AudioProc {
    let object: AudioObjectID
    let pid: pid_t
    let bundle: String
    let name: String
    let runningInput: Bool    // 正在采麦克风
    let runningOutput: Bool   // 正在出声
}

@available(macOS 14.2, *)
func audioProcesses() -> [AudioProc] {
    var a = addr(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(systemObject, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(systemObject, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.map { id in
        var pid: pid_t = 0
        _ = getProp(id, kAudioProcessPropertyPID, &pid)
        var inp: UInt32 = 0
        _ = getProp(id, kAudioProcessPropertyIsRunningInput, &inp)
        var out: UInt32 = 0
        _ = getProp(id, kAudioProcessPropertyIsRunningOutput, &out)
        let bundle = getString(id, kAudioProcessPropertyBundleID) ?? ""
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        return AudioProc(object: id, pid: pid, bundle: bundle, name: name,
                         runningInput: inp != 0, runningOutput: out != 0)
    }
}

@available(macOS 14.2, *)
func matching(_ query: String) -> [AudioProc] {
    let q = query.lowercased()
    if let pid = pid_t(query) { return audioProcesses().filter { $0.pid == pid } }   // 纯数字 = 按 PID(没名字的命令行进程用)
    return audioProcesses().filter {
        $0.bundle.lowercased().contains(q) || $0.name.lowercased().contains(q)
    }
}

@available(macOS 14.2, *)
func printList() {
    let procs = audioProcesses().sorted { $0.pid < $1.pid }
    print(String(format: "%-7@ %-5@ %-5@ %@", "PID", "MIC", "OUT", "BUNDLE / NAME"))
    for p in procs {
        let label = p.name.isEmpty ? p.bundle : (p.bundle.isEmpty ? p.name : "\(p.bundle)  (\(p.name))")
        print(String(format: "%-7d %-5@ %-5@ %@", p.pid, p.runningInput ? "yes" : "-", p.runningOutput ? "yes" : "-", label))
    }
    print("\n共 \(procs.count) 个进程。通话中再跑一次，看哪个进程的 MIC 变成 yes，那就是要 tap 的目标。")
}

// MARK: - 按墙钟对齐的写入器（两路共用）

// 每块音频按它自己的 host time 放到"从起录开始的第几秒"上；中间没数据的地方补静音。
// 不这样做的话，app 停送数据（Zoom 没人说话、换输出设备）那段会被直接跳过，
// 对方声道被压短、和麦克风声道对不上（2026-11-24 那场 Zoom：57 分钟会议，对方声道只有 29 分钟）。
final class AlignedWriter {
    let file: AVAudioFile
    let format: AVAudioFormat
    private let t0: UInt64
    private(set) var frames: Int64 = 0
    private let lock = NSLock()
    private var peak: Float = 0
    private var lastWrite: UInt64 = 0
    private(set) var filledSeconds = 0.0

    static let gapThreshold = 0.2    // 缺口超过这么多秒才补(小抖动不管)

    init(file: AVAudioFile, t0: UInt64) {
        self.file = file
        self.format = file.processingFormat
        self.t0 = t0
        self.lastWrite = AudioGetCurrentHostTime()
    }

    private func expectedFrames(at host: UInt64) -> Int64 {
        let ns = Double(AudioConvertHostTimeToNanos(host)) - Double(AudioConvertHostTimeToNanos(t0))
        return Int64(ns / 1e9 * format.sampleRate)
    }

    func write(_ buf: AVAudioPCMBuffer, host: UInt64?) {
        if let h = host, h > 0 {
            let gap = expectedFrames(at: h) - frames
            if gap > Int64(format.sampleRate * AlignedWriter.gapThreshold) { writeSilence(gap) }
        }
        do { try file.write(from: buf) } catch { return }
        frames += Int64(buf.frameLength)
        let p = AlignedWriter.peakOf(buf)
        lock.lock()
        if p > peak { peak = p }
        lastWrite = AudioGetCurrentHostTime()
        lock.unlock()
    }

    // 收尾时补到停止时刻，两路一样长
    func pad(to host: UInt64) {
        let gap = expectedFrames(at: host) - frames
        if gap > Int64(format.sampleRate * 0.05) { writeSilence(gap) }
    }

    private func writeSilence(_ n: Int64) {
        var left = n
        let ch = Int(format.channelCount)
        while left > 0 {
            let chunk = AVAudioFrameCount(min(left, 48_000))
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                  let data = b.floatChannelData else { return }
            b.frameLength = chunk
            if format.isInterleaved {
                memset(data[0], 0, Int(chunk) * ch * MemoryLayout<Float>.size)
            } else {
                for c in 0..<ch { memset(data[c], 0, Int(chunk) * MemoryLayout<Float>.size) }
            }
            do { try file.write(from: b) } catch { return }
            frames += Int64(chunk)
            left -= Int64(chunk)
        }
        filledSeconds += Double(n) / format.sampleRate
    }

    static func peakOf(_ b: AVAudioPCMBuffer) -> Float {
        guard let data = b.floatChannelData else { return 0 }
        let ch = Int(b.format.channelCount), n = Int(b.frameLength)
        var m: Float = 0
        if b.format.isInterleaved {
            let p = data[0]
            for i in 0..<(n * ch) { let v = abs(p[i]); if v > m { m = v } }
        } else {
            for c in 0..<ch { let p = data[c]; for i in 0..<n { let v = abs(p[i]); if v > m { m = v } } }
        }
        return m
    }

    // 上次取值以来的峰值(dBFS)，取完清零；纯数字静音返回 -120
    func takePeakDB() -> Double {
        lock.lock(); let p = peak; peak = 0; lock.unlock()
        return p > 0 ? max(-120, 20 * log10(Double(p))) : -120
    }

    func secondsSinceLastWrite() -> Double {
        lock.lock(); let w = lastWrite; lock.unlock()
        let now = AudioGetCurrentHostTime()
        guard now > w else { return 0 }
        return Double(AudioConvertHostTimeToNanos(now) - AudioConvertHostTimeToNanos(w)) / 1e9
    }
}

// 把一块输入转成文件格式(设备换了采样率/声道时用)
func makeConvertingWriter(from inFmt: AVAudioFormat, to w: AlignedWriter) -> (AVAudioPCMBuffer, UInt64?) -> Void {
    let out = w.format
    if inFmt == out { return { buf, host in w.write(buf, host: host) } }
    guard let conv = AVAudioConverter(from: inFmt, to: out) else { return { _, _ in } }
    return { buf, host in
        let cap = AVAudioFrameCount(Double(buf.frameLength) * out.sampleRate / inFmt.sampleRate) + 32
        guard let dst = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return }
        var consumed = false
        var err: NSError?
        conv.convert(to: dst, error: &err) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true; status.pointee = .haveData; return buf
        }
        guard err == nil, dst.frameLength > 0 else { return }
        w.write(dst, host: host)
    }
}

// MARK: - Process tap 录制（对方的声音）

@available(macOS 14.2, *)
final class TapRecorder {
    let writer: AlignedWriter
    private var objects: [AudioObjectID]
    private let resolve: () -> [AudioObjectID]
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "calltap.io")
    private var stopped = false
    private var pending: DispatchWorkItem?
    private var watchdog: Timer?
    private var lastRebuild = Date()
    private var outListener: AudioObjectPropertyListenerBlock?

    static let stallLimit = 3.0   // 对方声道这么多秒没回调 → 认为设备断了，重建

    // resolve: 重建时重新找一次目标进程(app 重启过音频对象会变)
    init(objects: [AudioObjectID], outURL: URL, t0: UInt64, resolve: @escaping () -> [AudioObjectID]) throws {
        self.objects = objects
        self.resolve = resolve
        let (tap, agg, fmt) = try TapRecorder.build(objects)
        tapID = tap; aggID = agg
        let file = try AVAudioFile(forWriting: outURL, settings: fmt.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: fmt.isInterleaved)
        writer = AlignedWriter(file: file, t0: t0)
        try startIO(inFmt: fmt)
        print("  tap 格式: \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) ch")

        // 换默认输出设备(插拔耳机、蓝牙连上/断开)时，聚合设备挂的还是旧设备，会断流 → 重建
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        let l: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRebuild("输出设备切换") }
        if AudioObjectAddPropertyListenerBlock(systemObject, &a, DispatchQueue.main, l) == noErr { outListener = l }
        // 兜底：任何原因导致回调停了(设备被拔、采样率变了)都重建
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self, !self.stopped else { return }
            // app 不出声时系统本来就不送数据(那段由 AlignedWriter 补静音)，不算断；
            // 只有"app 在出声、我们却收不到"才是设备断了
            if self.writer.secondsSinceLastWrite() > TapRecorder.stallLimit,
               Date().timeIntervalSince(self.lastRebuild) > TapRecorder.stallLimit,
               self.targetIsOutputting() {
                self.rebuild("app 在出声但对方声道 \(Int(TapRecorder.stallLimit)) 秒没数据")
            }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private func targetIsOutputting() -> Bool {
        let objs = resolve()
        return (objs.isEmpty ? objects : objs).contains { o in
            var out: UInt32 = 0
            return getProp(o, kAudioProcessPropertyIsRunningOutput, &out) == noErr && out != 0
        }
    }

    private static func build(_ objects: [AudioObjectID]) throws -> (AudioObjectID, AudioObjectID, AVAudioFormat) {
        let desc = CATapDescription(stereoMixdownOfProcesses: objects)
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted      // 你自己照常能听到
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tap), "创建 process tap")

        do {
            var outDev = AudioObjectID(kAudioObjectUnknown)
            try check(getProp(systemObject, kAudioHardwarePropertyDefaultOutputDevice, &outDev), "读默认输出设备")
            let outUID = getString(outDev, kAudioDevicePropertyDeviceUID) ?? ""
            let aggDesc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "calltap",
                kAudioAggregateDeviceUIDKey: "calltap-\(UUID().uuidString)",
                kAudioAggregateDeviceMainSubDeviceKey: outUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: desc.uuid.uuidString
                ]]
            ]
            var agg = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &agg), "创建聚合设备")
            var asbd = AudioStreamBasicDescription()
            guard getProp(tap, kAudioTapPropertyFormat, &asbd) == noErr,
                  let fmt = AVAudioFormat(streamDescription: &asbd) else {
                AudioHardwareDestroyAggregateDevice(agg)
                throw CallTapError("读 tap 格式失败")
            }
            return (tap, agg, fmt)
        } catch {
            AudioHardwareDestroyProcessTap(tap)
            throw error
        }
    }

    private func startIO(inFmt: AVAudioFormat) throws {
        let sink = makeConvertingWriter(from: inFmt, to: writer)
        var pid: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&pid, aggID, queue) { _, inInputData, inInputTime, _, _ in
            guard let buf = AVAudioPCMBuffer(pcmFormat: inFmt, bufferListNoCopy: inInputData, deallocator: nil) else { return }
            let ts = inInputTime.pointee
            let host: UInt64? = ts.mFlags.contains(.hostTimeValid) ? ts.mHostTime : nil
            sink(buf, host)
        }, "创建 IO proc")
        procID = pid
        try check(AudioDeviceStart(aggID, procID), "启动聚合设备")
    }

    private func teardown() {
        if let p = procID {
            AudioDeviceStop(aggID, p)
            AudioDeviceDestroyIOProcID(aggID, p)
            procID = nil
        }
        queue.sync {}     // 等正在写的那块写完
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID); aggID = AudioObjectID(kAudioObjectUnknown) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = AudioObjectID(kAudioObjectUnknown) }
    }

    private func scheduleRebuild(_ why: String) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.rebuild(why) }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func rebuild(_ why: String) {
        guard !stopped else { return }
        lastRebuild = Date()
        teardown()
        let fresh = resolve()
        if !fresh.isEmpty { objects = fresh }
        do {
            let (tap, agg, fmt) = try TapRecorder.build(objects)
            tapID = tap; aggID = agg
            try startIO(inFmt: fmt)
            print("  对方声道重建(\(why)): \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) ch")
        } catch {
            // 看门狗过几秒会再试
            print("  对方声道重建失败(\(why)): \(error)")
        }
    }

    // 调试用:把设备拆掉不重建,模拟"设备断了、回调停了",应由看门狗发现并重建
    func debugStall() {
        print("  [调试] 模拟断流")
        teardown()
    }

    func stop(at host: UInt64) {
        stopped = true
        pending?.cancel()
        watchdog?.invalidate()
        if let l = outListener {
            var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(systemObject, &a, DispatchQueue.main, l)
        }
        teardown()
        writer.pad(to: host)
    }
}

// MARK: - 麦克风录制（你的声音）

final class MicRecorder {
    let engine = AVAudioEngine()
    let writer: AlignedWriter
    private var observer: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private var wrote = 0                         // tap 写入心跳(跨线程 best-effort,只用于"是否在写"的存活判断)

    init(outURL: URL, t0: UInt64) throws {
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        let file = try AVAudioFile(forWriting: outURL, settings: fmt.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: fmt.isInterleaved)
        writer = AlignedWriter(file: file, t0: t0)   // 文件格式固定;设备换了要转回它再写
        installTap(inFmt: fmt)
        try engine.start()
        print("  麦克风: \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) ch")
        // 切换输入设备(拔耳机、从耳机切到内置扬声器/麦等)时 AVAudioEngine 会自动停。
        // 不接这个通知就会像 2026-11-04 那通 Zoom 一样:麦轨中途断掉,只剩对方。
        // 去抖后重连;重连后再查心跳,没恢复写入就再重连(切换瞬间 HAL 可能还没真正送数据)。
        // 重连期间的空档由 AlignedWriter 按时间补静音,不会错位。
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.scheduleReconfigure() }
    }

    private func installTap(inFmt: AVAudioFormat) {
        let sink = makeConvertingWriter(from: inFmt, to: writer)
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] buf, when in
            sink(buf, when.isHostTimeValid ? when.hostTime : nil)
            self?.wrote &+= 1
        }
    }

    // 配置变化会连发多条,去抖 0.5s 合并,也给新设备一点就绪时间
    private func scheduleReconfigure() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.reconfigure(attempt: 0) }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    // 设备切换后引擎已停:重装 tap+重启,再确认真的在写;没动静就再重连(格式没就绪也重试)
    private func reconfigure(attempt: Int) {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let inFmt = engine.inputNode.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else {
            if attempt < 10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.reconfigure(attempt: attempt + 1)
                }
            }
            return
        }
        installTap(inFmt: inFmt)
        do {
            try engine.start()
        } catch {
            FileHandle.standardError.write("  麦克风重连失败: \(error)\n".data(using: .utf8) ?? Data())
            if attempt < 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.reconfigure(attempt: attempt + 1)
                }
            }
            return
        }
        print("  麦克风设备切换 → 重连中: \(Int(inFmt.sampleRate)) Hz, \(inFmt.channelCount) ch")
        let before = wrote
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self else { return }
            if self.wrote != before {
                print("  麦克风已恢复采集")
            } else if attempt < 6 {
                print("  麦克风重连后仍无数据,重试(\(attempt + 1))")
                self.reconfigure(attempt: attempt + 1)
            } else {
                FileHandle.standardError.write("  麦克风重连多次仍无数据,放弃\n".data(using: .utf8) ?? Data())
            }
        }
    }

    func stop(at host: UInt64) {
        pending?.cancel()
        if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writer.pad(to: host)
    }
}

func requestMicAccess() -> Bool {
    let sem = DispatchSemaphore(value: 0)
    var ok = false
    AVCaptureDevice.requestAccess(for: .audio) { ok = $0; sem.signal() }
    sem.wait()
    return ok
}

// MARK: - 一次录音 session

@available(macOS 14.2, *)
final class Session {
    let dir: URL
    let tap: TapRecorder
    let mic: MicRecorder?
    private var meter: Timer?

    init(query: String, procs: [AudioProc]) throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("CallTap/\(query)-\(stamp)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        print("开始录音 → \(dir.path)")
        for p in procs { print("  tap 进程 \(p.pid) \(p.bundle) \(p.name)") }
        let t0 = AudioGetCurrentHostTime()     // 两路共用的时间零点
        tap = try TapRecorder(objects: procs.map { $0.object },
                              outURL: dir.appendingPathComponent("remote.caf"), t0: t0,
                              resolve: { matching(query).map { $0.object } })
        mic = try? MicRecorder(outURL: dir.appendingPathComponent("mic.caf"), t0: t0)
        if mic == nil { print("  麦克风没录上（权限或设备问题），只录对方") }

        // 每秒报一次两路峰值(dBFS)，看板据此判断"对方一直没声音"= 误录；-120 = 纯数字静音
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            print(String(format: "LEVEL remote=%.1f mic=%.1f",
                         self.tap.writer.takePeakDB(), self.mic?.writer.takePeakDB() ?? -120))
        }
        RunLoop.main.add(t, forMode: .common)
        meter = t
    }

    func stop() {
        meter?.invalidate()
        let now = AudioGetCurrentHostTime()
        tap.stop(at: now)
        mic?.stop(at: now)
        let filled = tap.writer.filledSeconds
        if filled >= 1 { print(String(format: "  对方声道补了 %.0f 秒静音(app 没送数据的时段)", filled)) }
        print("已停止，文件在 \(dir.path)")
        print("  转 m4a: afconvert -f m4af -d aac \(dir.path)/remote.caf \(dir.path)/remote.m4a")
    }
}

// MARK: - 命令

@available(macOS 14.2, *)
func runRecord(_ query: String) {
    let procs = matching(query)
    guard !procs.isEmpty else {
        print("没找到匹配 \"\(query)\" 的音频进程。先 ./calltap list 看看名字。")
        exit(1)
    }
    _ = requestMicAccess()
    let session: Session
    do { session = try Session(query: query, procs: procs) } catch { print("出错: \(error)"); exit(1) }

    signal(SIGINT, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    src.setEventHandler { session.stop(); exit(0) }
    src.resume()
    // 调试:kill -USR1 <pid> 模拟断流,强制重建对方声道(不用真去切输出设备)
    signal(SIGUSR1, SIG_IGN)
    let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    usr1.setEventHandler {
        session.tap.debugStall()
    }
    usr1.resume()
    print("录音中，Ctrl-C 结束")
    RunLoop.main.run()
}

@available(macOS 14.2, *)
func runWatch(_ query: String) {
    _ = requestMicAccess()
    var session: Session? = nil
    var idle = 0
    let idleLimit = 5   // 麦克风停用这么多秒后收尾

    signal(SIGINT, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    src.setEventHandler { session?.stop(); exit(0) }
    src.resume()

    print("监听 \"\(query)\"：它一开始用麦克风就录，Ctrl-C 退出")
    let timer = Timer(timeInterval: 1, repeats: true) { _ in
        let procs = matching(query)
        // 用"是否在采麦克风"判断通话中；只看 OUT 会被提示音之类误触发
        let inCall = procs.contains { $0.runningInput }
        if inCall {
            idle = 0
            if session == nil {
                do { session = try Session(query: query, procs: procs) }
                catch { print("开启失败: \(error)") }
            }
        } else if session != nil {
            idle += 1
            if idle >= idleLimit {
                session?.stop()
                session = nil
                idle = 0
            }
        }
    }
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.run()
}

// MARK: - main

guard #available(macOS 14.2, *) else {
    print("需要 macOS 14.2 或更新（Core Audio process tap）")
    exit(1)
}

let args = CommandLine.arguments
switch (args.count > 1 ? args[1] : "", args.count > 2 ? args[2] : nil) {
case ("list", _):
    printList()
case ("record", let q?):
    runRecord(q)
case ("watch", let q?):
    runWatch(q)
default:
    print("""
    用法:
      calltap list
      calltap record <app>
      calltap watch <app>
    """)
    exit(1)
}
