@preconcurrency import AVFAudio
import CallTapCore
import Foundation
import Speech
@testable import Transcription
import Testing

/// Real on-device transcription of speech made with `say`. Runs only where
/// the engine's model is already installed: these tests never download one
/// (that is a system-wide install). Word-error rate and timing are printed,
/// not asserted tightly (§10).
@Suite(.serialized) struct EngineTests {
    static let script = "Hi Mark, thanks for joining the call. I wanted to go over the quarterly budget before Friday. "
        + "We are about twelve percent over on travel, so let's cut the conference trip to Denver. "
        + "Can you send me the revised numbers by Wednesday afternoon?"
    static let english = Locale(identifier: "en-US")

    static func ready(_ engine: some Transcriber, _ locale: Locale = english) async -> Bool {
        await engine.availability(locale: locale) == .ready && Fixture.canSpeak
    }

    @Test(.enabled { await ready(SpeechTranscriberEngine()) })
    func speechTranscriberOnStereoCAF() async throws {
        let audio = try Fixture.english(format: .stereoCAF)
        let (segments, seconds) = try await Fixture.run(SpeechTranscriberEngine(), audio, Self.english)
        Fixture.report("SpeechTranscriber stereo 48k CAF", segments, seconds, reference: Self.script)
        #expect(segments.count >= 3)                      // sentence-sized
        #expect(Fixture.wordErrorRate(segments, Self.script) < 0.25)
        Fixture.expectOrderedWithin(segments, duration: try Fixture.duration(audio))
        #expect(segments.allSatisfy { $0.confidence != nil })
    }

    @Test(.enabled { await ready(SpeechTranscriberEngine()) })
    func speechTranscriberOnAAC() async throws {
        let audio = try Fixture.english(format: .aac)
        let (segments, seconds) = try await Fixture.run(SpeechTranscriberEngine(), audio, Self.english)
        Fixture.report("SpeechTranscriber AAC m4a", segments, seconds, reference: Self.script)
        #expect(Fixture.wordErrorRate(segments, Self.script) < 0.25)
    }

    @Test(.enabled { await ready(DictationEngine()) })
    func dictationSplitsIntoSentences() async throws {
        let audio = try Fixture.english(format: .stereoCAF)
        let (segments, seconds) = try await Fixture.run(DictationEngine(), audio, Self.english)
        Fixture.report("DictationTranscriber", segments, seconds, reference: Self.script)
        #expect(segments.count >= 3)                      // one ~14 s result split at punctuation
        #expect(Fixture.wordErrorRate(segments, Self.script) < 0.25)
        Fixture.expectOrderedWithin(segments, duration: try Fixture.duration(audio))
    }

    @Test(.enabled { await ready(LegacySpeechEngine()) })
    func legacyEngine() async throws {
        let audio = try Fixture.english(format: .stereoCAF)
        guard let (segments, seconds) = try await Fixture.runUnlessDictationOff(LegacySpeechEngine(), audio, Self.english)
        else { return }
        Fixture.report("SFSpeechRecognizer on-device", segments, seconds, reference: Self.script)
        #expect(Fixture.wordErrorRate(segments, Self.script) < 0.25)
        Fixture.expectOrderedWithin(segments, duration: try Fixture.duration(audio))
    }

    /// Past 55 s the legacy engine must chunk and offset: the second copy of
    /// the script (after 50 s of silence) must come back with late timestamps.
    @Test(.enabled { await ready(LegacySpeechEngine()) })
    func legacyEngineChunksLongFiles() async throws {
        let audio = try Fixture.english(format: .padded(silence: 50))
        let duration = try Fixture.duration(audio)
        #expect(duration > LegacySpeechEngine.maxChunkSeconds)
        guard let (segments, seconds) = try await Fixture.runUnlessDictationOff(LegacySpeechEngine(), audio, Self.english)
        else { return }
        Fixture.report("SFSpeechRecognizer, \(Int(duration)) s padded", segments, seconds,
                       reference: Self.script + " " + Self.script)
        let late = segments.filter { $0.start > 55 }
        #expect(!late.isEmpty)
        #expect(Fixture.wordErrorRate(late, Self.script) < 0.3)
        Fixture.expectOrderedWithin(segments, duration: duration)
    }

    /// Runs only after someone has installed the zh-CN model (§14).
    @Test(.enabled { await ready(SpeechTranscriberEngine(), Locale(identifier: "zh-CN")) })
    func speechTranscriberMandarin() async throws {
        let audio = try Fixture.mandarin()
        let (segments, seconds) = try await Fixture.run(SpeechTranscriberEngine(), audio, Locale(identifier: "zh-CN"))
        Fixture.report("SpeechTranscriber zh-CN (character error rate)", segments, seconds, reference: Self.mandarinScript)
        #expect(!segments.isEmpty)
    }

    static let mandarinScript = "王老师，下周五我们开会讨论课程安排。请带上上次的会议记录，并把预算表发到我的邮箱。"

    @Test(.enabled { await ready(SpeechTranscriberEngine()) })
    func cancellingStopsTheStream() async throws {
        let audio = try Fixture.english(format: .stereoCAF)
        let task = Task {
            var count = 0
            for try await _ in SpeechTranscriberEngine().transcribe(audio, locale: Self.english) { count += 1 }
            return count
        }
        task.cancel()
        _ = await task.result                             // must return, not hang
    }

    @Test func missingFileFailsCleanly() async throws {
        let missing = FileManager.default.temporaryDirectory.appending(path: "calltap-missing-\(UUID()).caf")
        guard let engine = await TranscriberChooser.engine(for: Self.english),
              await engine.availability(locale: Self.english) == .ready else { return }
        await #expect(throws: (any Error).self) {
            for try await _ in engine.transcribe(missing, locale: Self.english) {}
        }
    }

    /// zh-CN is usually not installed. Asking must neither download it nor
    /// leave one of the five `AssetInventory` reservations behind.
    @Test func availabilityNeverDownloads() async throws {
        guard #available(macOS 26, *) else { return }
        let zh = Locale(identifier: "zh-CN")
        let reservedBefore = await AssetInventory.reservedLocales
        let installedBefore = await SpeechTranscriber.installedLocales
        let started = ContinuousClock.now
        let st = await SpeechTranscriberEngine().availability(locale: zh)
        let dt = await DictationEngine().availability(locale: zh)
        let elapsed = ContinuousClock.now - started
        print("[availability] zh-CN SpeechTranscriber=\(st) Dictation=\(dt) in \(elapsed)")
        // Machines without SpeechTranscriber (CI runners) report unsupported; the
        // point of this test, that asking never downloads, is checked below either way.
        if case .unsupported = st {
            print("[skip] SpeechTranscriber unsupported here; only checking that nothing was downloaded")
        } else if !installedBefore.contains(where: { $0.identifier(.bcp47) == "zh-CN" }) {
            #expect(st == .needsDownload)
        }
        #expect(await SpeechTranscriber.installedLocales.count == installedBefore.count)
        #expect(Set(await AssetInventory.reservedLocales) == Set(reservedBefore))
        #expect(elapsed < .seconds(10))                   // a download would take far longer
        // Transcribing without the model fails with an actionable error, not SFSpeechErrorDomain 5.
        if st == .needsDownload {
            let audio = try Fixture.english(format: .stereoCAF)
            await #expect(throws: TranscriptionError.modelNotInstalled("zh-CN")) {
                for try await _ in SpeechTranscriberEngine().transcribe(audio, locale: zh) {}
            }
        }
    }

    @Test func chooserPrefersSpeechTranscriberThenDictation() async {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return }
        #expect(type(of: await TranscriberChooser.engine(for: Locale(identifier: "zh-Hans"))!).id == SpeechTranscriberEngine.id)
        #expect(type(of: await TranscriberChooser.engine(for: Locale(identifier: "ru-RU"))!).id == DictationEngine.id)
        #expect(await TranscriberChooser.resolvedLocale(for: Locale(identifier: "zh-Hans"))?.identifier(.bcp47) == "zh-CN")
        #expect(await TranscriberChooser.resolvedLocale(for: Locale(identifier: "en"))?.region != nil)
        #expect(await TranscriberChooser.engine(for: Locale(identifier: "tlh")) == nil)   // Klingon
    }

    @Test func supportedLocalesForSettings() async {
        let options = await TranscriberChooser.supportedLocales()
        print("[locales] \(options.count): " + options.prefix(5).map { "\($0.id) \($0.displayName)" }.joined(separator: ", "))
        #expect(!options.isEmpty)
        #expect(Set(options.map(\.id)).count == options.count)
        #expect(options.allSatisfy { $0.locale.region != nil && !$0.displayName.isEmpty })
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            #expect(options.first { $0.id == "zh-CN" }?.engineID == SpeechTranscriberEngine.id)
            #expect(options.first { $0.id == "ru-RU" }?.engineID == DictationEngine.id)
        }
    }
}

/// `say`-generated audio in the formats calltap records.
enum Fixture {
    enum Format: Hashable {
        /// 48 kHz stereo Float32 CAF, like `remote.caf`.
        case stereoCAF
        /// AAC `.m4a`, like a compressed track.
        case aac
        /// The script, `silence` seconds of nothing, the script again (mono CAF).
        case padded(silence: Double)
    }

    static var canSpeak: Bool { FileManager.default.isExecutableFile(atPath: "/usr/bin/say") }

    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "calltap-transcription-tests-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func english(format: Format) throws -> URL {
        let aiff = directory.appending(path: "en.aiff")
        if !FileManager.default.fileExists(atPath: aiff.path) {
            try shell("/usr/bin/say", "-v", "Samantha", "-o", aiff.path, EngineTests.script)
        }
        switch format {
        case .stereoCAF:
            let out = directory.appending(path: "en-stereo48k.caf")
            if !FileManager.default.fileExists(atPath: out.path) {
                try shell("/usr/bin/afconvert", "-f", "caff", "-d", "LEF32@48000", "-c", "2", aiff.path, out.path)
            }
            return out
        case .aac:
            let out = directory.appending(path: "en.m4a")
            if !FileManager.default.fileExists(atPath: out.path) {
                try shell("/usr/bin/afconvert", "-f", "m4af", "-d", "aac", "-b", "64000", aiff.path, out.path)
            }
            return out
        case .padded(let silence):
            let out = directory.appending(path: "en-padded-\(Int(silence)).caf")
            if !FileManager.default.fileExists(atPath: out.path) { try pad(aiff, silence: silence, to: out) }
            return out
        }
    }

    static func mandarin() throws -> URL {
        let out = directory.appending(path: "zh.aiff")
        if !FileManager.default.fileExists(atPath: out.path) {
            try shell("/usr/bin/say", "-v", "Tingting", "-o", out.path, EngineTests.mandarinScript)
        }
        return out
    }

    private static func pad(_ source: URL, silence: Double, to out: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let speech = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.length)))
        try input.read(into: speech)
        let gapFrames = AVAudioFrameCount(silence * format.sampleRate)
        let gap = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: gapFrames))
        gap.frameLength = gapFrames                                     // zero-filled
        let output = try AVAudioFile(forWriting: out, settings: format.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        for buffer in [speech, gap, speech] { try output.write(from: buffer) }
    }

    static func duration(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// `run`, or nil where the system has Siri and Dictation turned off (CI runners):
    /// SFSpeechRecognizer then fails with kLSRErrorDomain 201 however ready it claims to be.
    static func runUnlessDictationOff(_ engine: some Transcriber, _ audio: URL,
                                      _ locale: Locale) async throws -> ([Segment], Double)? {
        do {
            return try await run(engine, audio, locale)
        } catch let error as NSError where error.domain == "kLSRErrorDomain" && error.code == 201 {
            print("[skip] \(error.localizedDescription)")
            return nil
        }
    }

    static func run(_ engine: some Transcriber, _ audio: URL, _ locale: Locale) async throws -> ([Segment], Double) {
        let clock = ContinuousClock()
        var segments: [Segment] = []
        let elapsed = try await clock.measure {
            for try await segment in engine.transcribe(audio, locale: locale) { segments.append(segment) }
        }
        return (segments, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
    }

    static func expectOrderedWithin(_ segments: [Segment], duration: Double,
                                    sourceLocation: SourceLocation = #_sourceLocation) {
        for s in segments {
            #expect(s.start >= 0 && s.start <= s.end && s.end <= duration + 0.5, "\(s)", sourceLocation: sourceLocation)
            #expect(s.text == s.text.trimmingCharacters(in: .whitespacesAndNewlines) && !s.text.isEmpty,
                    sourceLocation: sourceLocation)
        }
        #expect(zip(segments, segments.dropFirst()).allSatisfy { $0.start <= $1.start }, sourceLocation: sourceLocation)
    }

    /// Word-level Levenshtein distance over the reference length, with
    /// digits spelled as the script says them ("12%" → "twelve percent").
    static func wordErrorRate(_ segments: [Segment], _ reference: String) -> Double {
        func words(_ s: String) -> [String] {
            Tokenizer.tokens(s.replacingOccurrences(of: "12%", with: "twelve percent")
                .replacingOccurrences(of: "%", with: " percent"))
        }
        let hyp = words(segments.map(\.text).joined(separator: " ")), ref = words(reference)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        var row = Array(0...hyp.count)
        for (i, r) in ref.enumerated() {
            var next = [i + 1] + Array(repeating: 0, count: hyp.count)
            for (j, h) in hyp.enumerated() {
                next[j + 1] = min(row[j] + (r == h ? 0 : 1), row[j + 1] + 1, next[j] + 1)
            }
            row = next
        }
        return Double(row[hyp.count]) / Double(ref.count)
    }

    static func report(_ name: String, _ segments: [Segment], _ seconds: Double, reference: String) {
        let wer = wordErrorRate(segments, reference)
        print(String(format: "[accuracy] %@: WER %.1f%%, %d segments, %.2f s", name, wer * 100, segments.count, seconds))
        for s in segments {
            print(String(format: "    [%6.2f–%6.2f] %@ (%.2f)", s.start, s.end, s.text, s.confidence ?? -1))
        }
    }

    @discardableResult
    static func shell(_ tool: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TranscriptionError.unreadableAudio("\(tool) exited \(process.terminationStatus)")
        }
        return process.terminationStatus
    }
}
