import CallTapCore
import Foundation
import Library
@testable import Recording
import Summary
import Testing
import Transcription

/// A library with finished sessions and a queue whose engines are fakes that log their work.
final class QueueHarness: Sendable {
    let root = scratchDirectory("calltap-queue")
    let store: SessionStore
    let log = WorkLog()
    let summaryTitle = Locked("Trip planning")
    let options = Locked(ProcessingOptions(locale: Locale(identifier: "en-US"), hookPath: "/usr/bin/true"))
    let transcriberAvailability = Locked<Availability?>(.ready)
    let failCompress = Locked(false)
    /// Compress answers "not settled" for these sessions until the time given.
    let unsettledUntil = Locked<[UUID: Date]>([:])
    /// Compress answers "not settled, 0.3 s left" the first time only, however late that is.
    let unsettledOnce = Locked<Set<UUID>>([])

    var stateFile: URL { root.appendingPathComponent("support/queue.json") }

    init() {
        store = SessionStore(root: root.appendingPathComponent("Library"))
    }

    func makeQueue(store: SessionStore? = nil, offlineRetrySeconds: TimeInterval = 60) -> PostProcessingQueue {
        let log = log, title = summaryTitle, options = options
        let availability = transcriberAvailability, failCompress = failCompress, unsettled = unsettledUntil
        let unsettledOnce = unsettledOnce
        return PostProcessingQueue(
            store: store ?? self.store, stateFile: stateFile, options: { options.value },
            engines: ProcessingEngines(
                compress: { id, store, progress in
                    let folder = try await store.folder(for: id).url
                    let firstTry = unsettledOnce.withLock { $0.remove(id) != nil }
                    if firstTry {
                        log.add("unsettled \(folder.lastPathComponent)")
                        throw Compressor.Failure.notSettled(secondsLeft: 0.3)
                    }
                    if let until = unsettled.value[id], until > Date() {
                        log.add("unsettled \(folder.lastPathComponent)")
                        throw Compressor.Failure.notSettled(secondsLeft: until.timeIntervalSinceNow)
                    }
                    log.add("compress \(folder.lastPathComponent)")
                    progress(0.5)
                    // What Compressor.compressSession does to the manifest, without encoding.
                    if failCompress.value {
                        let failure = Compressor.Failure.encodingFailed("encoder refused")
                        try await store.update(id) { m in
                            for i in m.tracks.indices { m.tracks[i].compressionError = failure.description }
                        }
                        return Compressor.SessionResult(failed: [.remote: failure, .mic: failure])
                    }
                    for name in ["remote", "mic"] {
                        try Data("aac".utf8).write(to: folder.appendingPathComponent("\(name).m4a"))
                    }
                    try await store.update(id) { m in
                        for i in m.tracks.indices {
                            m.tracks[i].file = m.tracks[i].name.rawValue + ".m4a"
                            m.tracks[i].codec = .aac
                        }
                    }
                    return Compressor.SessionResult(compressed: [.remote, .mic])
                },
                transcriber: { _ in availability.value.map { FakeTranscriber(log: log, availability: $0) } },
                summarizer: FakeSummarizer(log: log, title: title),
                summarizerID: "fake.summarizer",
                runHook: { exe, folder, manifest in
                    log.add("hook \(folder.lastPathComponent)")
                    return HookStatus(exitCode: 0, stderrTail: "", duration: 0.1, timedOut: false, ranAt: Date())
                }),
            offlineRetrySeconds: offlineRetrySeconds)
    }

    /// A finished two-track session, as the controller leaves it.
    func session(_ app: String = "Calltap Test Call", in store: SessionStore? = nil) async throws -> SessionFolder {
        let store = store ?? self.store
        let folder = try await store.create(app: app, bundleID: "us.zoom.xos",
                                            detection: DetectionInfo(mode: .auto, trigger: "output+mic"))
        for name in ["remote.caf", "mic.caf"] {
            try Data(count: 8192).write(to: folder.url.appendingPathComponent(name))
        }
        try await store.update(folder.id) { m in
            m.endedAt = m.startedAt.addingTimeInterval(1800)
            m.tracks = [TrackEntry(name: .remote, file: "remote.caf", duration: 1800),
                        TrackEntry(name: .mic, file: "mic.caf", duration: 1800)]
        }
        return folder
    }

    func manifest(_ id: UUID) async throws -> SessionManifest {
        try #require(try await store.all().first { $0.id == id })
    }
}

@Suite struct PostProcessingQueueTests {
    @Test func runsEveryStepAndWritesTheArtifacts() async throws {
        let h = QueueHarness()
        let folder = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(folder.id)
        await queue.waitUntilIdle()

        let name = folder.url.lastPathComponent
        #expect(h.log.entries.value == ["compress \(name)", "transcribe-remote \(name)",
                                        "transcribe-mic \(name)", "summarize", "hook \(name)"]
                || h.log.entries.value == ["compress \(name)", "transcribe-mic \(name)",
                                           "transcribe-remote \(name)", "summarize", "hook \(name)"])
        let m = try await h.manifest(folder.id)
        #expect(m.tracks.map(\.file) == ["remote.m4a", "mic.m4a"])
        #expect(m.tracks.allSatisfy { $0.codec == .aac })
        #expect(m.transcript == .done(file: "transcript.md", engine: FakeTranscriber.id, locale: "en-US"))
        #expect(m.summary == .done(file: "summary.md", engine: "fake.summarizer", locale: "en-US"))
        #expect(m.userTitle == "Trip planning")
        #expect(m.hook?.exitCode == 0)
        #expect(m.detection.echoSegmentsDropped == 0)

        let transcript = try String(contentsOf: folder.url.appendingPathComponent("transcript.md"), encoding: .utf8)
        #expect(transcript.contains("· Calltap Test Call · 30 min"))
        #expect(transcript.contains("**Them** [00:00:01] Hello there"))
        #expect(transcript.contains("**Me** [00:00:04] Hi!"))
        let summary = try String(contentsOf: folder.url.appendingPathComponent("summary.md"), encoding: .utf8)
        #expect(summary.hasPrefix("# Trip planning\n"))
        #expect(summary.contains("## Key points"))
        #expect(summary.contains("## Action items\n\n- [ ] Call back"))
        let json = try Data(contentsOf: folder.url.appendingPathComponent("transcript.json"))
        #expect(try SessionManifest.decoder.decode(Transcript.self, from: json).lines.count == 3)
        #expect(await queue.pending().isEmpty)
        #expect(try String(contentsOf: h.stateFile, encoding: .utf8).contains("\"items\":[]"))
    }

    @Test func oneSessionAtATimeInOrder() async throws {
        let h = QueueHarness()
        let a = try await h.session("A"), b = try await h.session("B"), c = try await h.session("C")
        let queue = h.makeQueue()
        await queue.setPaused(true)
        for s in [a, b, c] { await queue.enqueue(s.id) }
        await queue.enqueue(a.id)   // already queued: ignored
        #expect(await queue.pending() == [a.id, b.id, c.id])
        #expect(h.log.entries.value.isEmpty)

        await queue.setPaused(false)
        await queue.waitUntilIdle()
        let hooks = h.log.entries.value.filter { $0.hasPrefix("hook") }
        #expect(hooks == [a, b, c].map { "hook \($0.url.lastPathComponent)" })
        // Each session finishes before the next one starts.
        let firstOfB = try #require(h.log.entries.value.firstIndex { $0.hasSuffix(b.url.lastPathComponent) })
        let lastOfA = try #require(h.log.entries.value.lastIndex { $0.hasSuffix(a.url.lastPathComponent) })
        #expect(lastOfA < firstOfB)
    }

    @Test func resumesAfterARestart() async throws {
        let h = QueueHarness()
        let a = try await h.session("A"), b = try await h.session("B")
        let first = h.makeQueue()
        await first.setPaused(true)
        await first.enqueue(a.id)
        await first.enqueue(b.id)

        let relaunched = h.makeQueue()
        #expect(await relaunched.pending() == [a.id, b.id])
        await relaunched.resume()
        await relaunched.waitUntilIdle()
        #expect(await relaunched.pending().isEmpty)
        #expect(try await h.manifest(a.id).hook != nil)
        #expect(try await h.manifest(b.id).hook != nil)
    }

    @Test func resumesMidPipelineWithoutRedoingEarlierSteps() async throws {
        let h = QueueHarness()
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        h.log.entries.value = []

        // A crash right after transcription: segments are in queue.json, merge is next.
        let item = PostProcessingQueue.Item(id: a.id, next: .merge,
                                            remote: [Segment(start: 2, end: 3, text: "Saved remote")],
                                            mic: [Segment(start: 5, end: 6, text: "Saved mic")],
                                            engine: "fake.transcriber", locale: "en-US")
        let state = #"{"schema":1,"items":["# + String(decoding: try JSONEncoder().encode(item), as: UTF8.self) + "]}"
        try Data(state.utf8).write(to: h.stateFile)

        let relaunched = h.makeQueue()
        await relaunched.resume()
        await relaunched.waitUntilIdle()
        #expect(h.log.entries.value == ["summarize", "hook \(a.url.lastPathComponent)"])
        let transcript = try String(contentsOf: a.url.appendingPathComponent("transcript.md"), encoding: .utf8)
        #expect(transcript.contains("Saved remote"))
    }

    @Test func retryRerunsFromTheStepAndTrashesOldFilesOnlyAfterWritingNewOnes() async throws {
        let h = QueueHarness()
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        h.log.entries.value = []

        h.summaryTitle.value = "Trip planning, take two"
        await queue.retry(a.id, from: .summarize)
        await queue.waitUntilIdle()
        #expect(h.log.entries.value == ["summarize", "hook \(a.url.lastPathComponent)"])
        let summary = try String(contentsOf: a.url.appendingPathComponent("summary.md"), encoding: .utf8)
        #expect(summary.hasPrefix("# Trip planning, take two"))
        #expect(try await h.manifest(a.id).userTitle == "Trip planning, take two")
        #expect(!FileManager.default.fileExists(atPath: a.url.appendingPathComponent(".summary.md.new").path))

        // A title the user typed is never replaced.
        try await h.store.update(a.id) { $0.userTitle = "Call with the landlord" }
        h.summaryTitle.value = "Something else"
        await queue.retry(a.id, from: .summarize)
        await queue.waitUntilIdle()
        #expect(try await h.manifest(a.id).userTitle == "Call with the landlord")
    }

    @Test func retryFromMergeAfterFinishingTranscribesAgain() async throws {
        let h = QueueHarness()
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        h.log.entries.value = []
        await queue.retry(a.id, from: .merge)
        await queue.waitUntilIdle()
        #expect(h.log.entries.value.contains { $0.hasPrefix("transcribe-remote") })
        #expect(!h.log.entries.value.contains { $0.hasPrefix("compress") })
    }

    @Test func noSpeechEngineMarksTheTranscriptUnavailableAndStillRunsTheHook() async throws {
        let h = QueueHarness()
        h.transcriberAvailability.value = nil
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        let m = try await h.manifest(a.id)
        guard case .unavailable(let reason) = m.transcript else { Issue.record("\(m.transcript)"); return }
        #expect(reason.contains("en-US"))
        guard case .unavailable = m.summary else { Issue.record("\(m.summary)"); return }
        #expect(m.hook != nil)
        #expect(!FileManager.default.fileExists(atPath: a.url.appendingPathComponent("transcript.md").path))
    }

    @Test func modelNotDownloadedIsReportedNotDownloaded() async throws {
        let h = QueueHarness()
        h.transcriberAvailability.value = .needsDownload
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        guard case .unavailable(let reason) = try await h.manifest(a.id).transcript else {
            Issue.record("expected unavailable"); return
        }
        #expect(reason.contains("Settings"))
        #expect(!h.log.entries.value.contains { $0.hasPrefix("transcribe") })
    }

    @Test func switchedOffStepsSayWhy() async throws {
        let h = QueueHarness()
        h.options.value = ProcessingOptions(transcriptionEnabled: false, locale: Locale(identifier: "en-US"),
                                            summaryEnabled: false, hookPath: nil)
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        let m = try await h.manifest(a.id)
        #expect(m.transcript == .unavailable(reason: "Transcription is turned off in Settings."))
        #expect(m.summary == .unavailable(reason: "Summaries are turned off in Settings."))
        #expect(m.hook == nil)
    }

    @Test func compressionFailureKeepsTheCAFAndContinues() async throws {
        let h = QueueHarness()
        h.failCompress.value = true
        let a = try await h.session()
        let queue = h.makeQueue()
        let updates = Locked<[PostProcessingQueue.Update]>([])
        let listener = Task { for await u in queue.updates { updates.mutate { $0.append(u) } } }
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        let m = try await h.manifest(a.id)
        #expect(m.tracks.map(\.file) == ["remote.caf", "mic.caf"])
        #expect(m.tracks.allSatisfy { $0.compressionError == "encoding failed: encoder refused" })
        #expect(m.detection.healthFlags.isEmpty)
        guard case .done = m.transcript else { Issue.record("\(m.transcript)"); return }
        try await Task.sleep(for: .milliseconds(50))
        listener.cancel()
        #expect(updates.value.contains { $0.step == .compress && $0.error?.contains("encoder refused") == true })
        #expect(updates.value.contains { $0.step == .compress && $0.fraction == 0.5 })
        #expect(updates.value.contains { $0.step == .transcribe && $0.fraction != nil })
        #expect(updates.value.last?.finished == true)
    }

    @Test func aSessionTrashedWhileQueuedIsDropped() async throws {
        let h = QueueHarness()
        let a = try await h.session("A"), b = try await h.session("B")
        let queue = h.makeQueue()
        await queue.setPaused(true)
        await queue.enqueue(a.id)
        await queue.enqueue(b.id)
        try await h.store.trash(a.id)
        await queue.setPaused(false)
        await queue.waitUntilIdle()
        #expect(await queue.pending().isEmpty)
        #expect(try await h.manifest(b.id).hook != nil)
    }

    /// A library on a disk that is not mounted yet (login before the disk
    /// appears) must not make the queue forget its sessions.
    @Test func anOfflineLibraryKeepsItsSessionsQueued() async throws {
        let h = QueueHarness()
        let a = try await h.session("A")
        let queue = h.makeQueue(offlineRetrySeconds: 0.3)
        await queue.setPaused(true)
        await queue.enqueue(a.id)
        let library = h.store.root, parked = h.root.appendingPathComponent("Unmounted")
        try FileManager.default.moveItem(at: library, to: parked)
        await queue.setPaused(false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await queue.pending() == [a.id], "an unmounted library dropped its sessions")

        try FileManager.default.moveItem(at: parked, to: library)
        await queue.waitUntilIdle()
        #expect(await queue.pending().isEmpty)
        #expect(try await h.manifest(a.id).hook != nil)
    }

    @Test func aChineseCallGetsChineseSummaryHeadings() async throws {
        let h = QueueHarness()
        h.transcriberAvailability.value = nil
        let a = try await h.session()
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.waitUntilIdle()
        // A finished Chinese transcript, as merge leaves it; then summarize again.
        let transcript = Transcript(lines: [
            Transcript.Line(speaker: .them, segment: Segment(start: 1, end: 3, text: "我们下周一上午十点开会，请把预算表发给财务部。")),
        ])
        try SessionManifest.encoder.encode(transcript).write(to: a.url.appendingPathComponent("transcript.json"))
        try await h.store.update(a.id) { $0.transcript = .done(file: "transcript.md", engine: "fake", locale: "zh-CN") }
        await queue.retry(a.id, from: .summarize)
        await queue.waitUntilIdle()
        let summary = try String(contentsOf: a.url.appendingPathComponent("summary.md"), encoding: .utf8)
        #expect(summary.contains("## 要点"))
        #expect(summary.contains("## 待办事项"))
    }

    @Test func unsettledAudioWaitsWithoutBlockingTheNextSession() async throws {
        let h = QueueHarness()
        let a = try await h.session("A"), b = try await h.session("B")
        h.unsettledOnce.value = [a.id]   // not a deadline: a busy CI runner reaches A late
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        await queue.enqueue(b.id)
        await queue.waitUntilIdle()
        let entries = h.log.entries.value
        let names = (a: a.url.lastPathComponent, b: b.url.lastPathComponent)
        #expect(entries.first == "unsettled \(names.a)")
        let hookB = try #require(entries.firstIndex(of: "hook \(names.b)"))
        let compressA = try #require(entries.firstIndex(of: "compress \(names.a)"))
        #expect(hookB < compressA, "B is not held up by A")
        #expect(try await h.manifest(a.id).hook != nil)
        #expect(await queue.pending().isEmpty)
    }

    /// While its audio settles, a session reads "waiting", not "compressing".
    @Test func unsettledAudioReportsWaitingNotWorking() async throws {
        let h = QueueHarness()
        let a = try await h.session("A")
        h.unsettledUntil.value = [a.id: Date().addingTimeInterval(60)]
        let queue = h.makeQueue()
        var updates = queue.updates.makeAsyncIterator()
        await queue.enqueue(a.id)
        var seen: [PostProcessingQueue.Update] = []
        while seen.count < 2, let u = await updates.next() { seen.append(u) }
        #expect(seen.map(\.step) == [.compress, nil])
        #expect(seen.last?.finished == false)
        #expect(await queue.pending() == [a.id])
    }

    @Test func newWorkWakesAWaitingQueue() async throws {
        let h = QueueHarness()
        let a = try await h.session("A"), b = try await h.session("B")
        h.unsettledUntil.value = [a.id: Date().addingTimeInterval(60)]
        let queue = h.makeQueue()
        await queue.enqueue(a.id)
        try await Task.sleep(for: .milliseconds(100))
        await queue.enqueue(b.id)
        let deadline = Date().addingTimeInterval(5)
        while try await h.manifest(b.id).hook == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try await h.manifest(b.id).hook != nil)
        #expect(await queue.pending() == [a.id])
        #expect(try String(contentsOf: h.stateFile, encoding: .utf8).contains("notBefore"))
    }

    @Test func sessionsFinishInTheLibraryTheyWereQueuedIn() async throws {
        let h = QueueHarness()
        let a = try await h.session("A")
        let queue = h.makeQueue()
        await queue.setPaused(true)
        await queue.enqueue(a.id)

        let moved = SessionStore(root: h.root.appendingPathComponent("Moved Library"))
        await queue.setStore(moved)
        let b = try await h.session("B", in: moved)
        await queue.enqueue(b.id)
        await queue.setPaused(false)
        await queue.waitUntilIdle()
        #expect(try await h.manifest(a.id).hook != nil)
        #expect(try #require(try await moved.all().first { $0.id == b.id }).hook != nil)
        #expect(await queue.store.root == moved.root)
    }

    @Test func unreadableStateFileStartsEmpty() async throws {
        let h = QueueHarness()
        try FileManager.default.createDirectory(at: h.stateFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: h.stateFile)
        #expect(await h.makeQueue().pending().isEmpty)
    }
}
