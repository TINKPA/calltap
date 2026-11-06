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

// MARK: - Process tap 录制（对方的声音）

@available(macOS 14.2, *)
final class TapRecorder {
    let tapID: AudioObjectID
    let aggID: AudioObjectID
    var procID: AudioDeviceIOProcID?
    let file: AVAudioFile
    let queue = DispatchQueue(label: "calltap.io")

    init(objects: [AudioObjectID], outURL: URL) throws {
        let desc = CATapDescription(stereoMixdownOfProcesses: objects)
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted      // 你自己照常能听到
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tap), "创建 process tap")
        tapID = tap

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
        aggID = agg

        var asbd = AudioStreamBasicDescription()
        try check(getProp(tapID, kAudioTapPropertyFormat, &asbd), "读 tap 格式")
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw CallTapError("tap 格式无效") }
        file = try AVAudioFile(forWriting: outURL, settings: format.settings,
                               commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
        let f = file

        var pid: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&pid, aggID, queue) { _, inInputData, _, _, _ in
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil) else { return }
            try? f.write(from: buf)
        }, "创建 IO proc")
        procID = pid
        try check(AudioDeviceStart(aggID, procID), "启动聚合设备")
        print("  tap 格式: \(Int(format.sampleRate)) Hz, \(format.channelCount) ch")
    }

    func stop() {
        if let p = procID {
            AudioDeviceStop(aggID, p)
            AudioDeviceDestroyIOProcID(aggID, p)
        }
        AudioHardwareDestroyAggregateDevice(aggID)
        AudioHardwareDestroyProcessTap(tapID)
    }
}

// MARK: - 麦克风录制（你的声音）

final class MicRecorder {
    let engine = AVAudioEngine()
    let file: AVAudioFile
    private let fileFormat: AVAudioFormat        // 文件固定格式;设备换了要转回它再写
    private var observer: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private var wrote = 0                         // tap 写入心跳(跨线程 best-effort,只用于"是否在写"的存活判断)

    init(outURL: URL) throws {
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        file = try AVAudioFile(forWriting: outURL, settings: fmt.settings,
                               commonFormat: .pcmFormatFloat32, interleaved: fmt.isInterleaved)
        fileFormat = file.processingFormat
        installTap(inFmt: fmt)
        try engine.start()
        print("  麦克风: \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) ch")
        // 切换输入设备(拔耳机、从耳机切到内置扬声器/麦等)时 AVAudioEngine 会自动停。
        // 不接这个通知就会像 2026-11-04 那通 Zoom 一样:麦轨中途断掉,只剩对方。
        // 去抖后重连;重连后再查心跳,没恢复写入就再重连(切换瞬间 HAL 可能还没真正送数据)。
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.scheduleReconfigure() }
    }

    private func installTap(inFmt: AVAudioFormat) {
        let out = fileFormat
        let conv: AVAudioConverter? = (inFmt == out) ? nil : AVAudioConverter(from: inFmt, to: out)
        let f = file
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] buf, _ in
            if let conv = conv {
                let cap = AVAudioFrameCount(Double(buf.frameLength) * out.sampleRate / inFmt.sampleRate) + 32
                guard let dst = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return }
                var consumed = false
                var err: NSError?
                conv.convert(to: dst, error: &err) { _, status in
                    if consumed { status.pointee = .noDataNow; return nil }
                    consumed = true; status.pointee = .haveData; return buf
                }
                guard err == nil, dst.frameLength > 0 else { return }
                try? f.write(from: dst)
            } else {
                try? f.write(from: buf)
            }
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

    func stop() {
        pending?.cancel()
        if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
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

    init(query: String, procs: [AudioProc]) throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("CallTap/\(query)-\(stamp)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        print("开始录音 → \(dir.path)")
        for p in procs { print("  tap 进程 \(p.pid) \(p.bundle) \(p.name)") }
        tap = try TapRecorder(objects: procs.map { $0.object }, outURL: dir.appendingPathComponent("remote.caf"))
        mic = try? MicRecorder(outURL: dir.appendingPathComponent("mic.caf"))
        if mic == nil { print("  麦克风没录上（权限或设备问题），只录对方") }
    }

    func stop() {
        tap.stop()
        mic?.stop()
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
