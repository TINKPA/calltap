import CallTapCore
import Foundation
@testable import Library
import Testing

@Suite struct DiagnosticsTests {
    private func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func archiveHasManifestsAndLogsButNoAudio() async throws {
        let box = try Sandbox()
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        try await store.setTitle("Call with a named person", for: folder.id)
        try await store.setTags(["private"], for: folder.id)
        try await store.update(folder.id) {
            $0.hook = HookStatus(exitCode: 1, stderrTail: "could not file the call with Alex Example\n", duration: 1,
                                 timedOut: false, ranAt: Date())
        }
        try AudioFixture.write(folder.url.appendingPathComponent("remote.caf"), seconds: 0.2, channels: 2)
        try Data("secret words".utf8).write(to: folder.url.appendingPathComponent("transcript.md"))
        let extra = box.base.appendingPathComponent("queue.json")
        try Data("{}".utf8).write(to: extra)
        let audioExtra = box.base.appendingPathComponent("stray.m4a")
        try Data("x".utf8).write(to: audioExtra)
        Log.library.info("diagnostics test marker")

        let out = box.base.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let zip = try await Diagnostics.export(libraryRoot: box.root, to: out,
                                               options: .init(extraFiles: [extra, audioExtra]),
                                               trasher: box.trasher)
        #expect(zip.deletingLastPathComponent().lastPathComponent == "out")
        #expect(zip.pathExtension == "zip")

        let entries = try run("/usr/bin/zipinfo", ["-1", zip.path]).split(separator: "\n").map(String.init)
        let session = folder.url.lastPathComponent
        #expect(entries.contains { $0.hasSuffix("sessions/\(session)/session.json") })
        #expect(entries.contains { $0.hasSuffix("sessions/\(session)/files.txt") })
        #expect(entries.contains { $0.hasSuffix("process-log.txt") })
        #expect(entries.contains { $0.hasSuffix("system.txt") })
        #expect(entries.contains { $0.hasSuffix("extra/queue.json") })
        #expect(!entries.contains { $0.hasSuffix(".caf") || $0.hasSuffix(".m4a") || $0.hasSuffix(".md") })

        let manifestEntry = try #require(entries.first { $0.hasSuffix("/session.json") })
        let manifestText = try run("/usr/bin/unzip", ["-p", zip.path, manifestEntry])
        #expect(!manifestText.contains("named person"), "titles are redacted")
        #expect(!manifestText.contains("private"), "tags are redacted")
        #expect(!manifestText.contains("Alex Example"), "the hook's stderr is redacted")
        #expect(manifestText.contains("redacted, 42 bytes"))
        #expect(manifestText.contains("us.zoom.xos"))

        let listing = try run("/usr/bin/unzip", ["-p", zip.path, try #require(entries.first { $0.hasSuffix("files.txt") })])
        #expect(listing.contains("remote.caf") && listing.contains("transcript.md"), "names listed")
        #expect(!listing.contains("secret words"))
    }

    @Test func explicitPathReplacesAnOldArchiveViaTheTrasher() async throws {
        let box = try Sandbox()
        let target = box.base.appendingPathComponent("report.zip")
        try Data("old".utf8).write(to: target)
        let zip = try await Diagnostics.export(libraryRoot: box.root, to: target, trasher: box.trasher)
        #expect(zip == target)
        #expect(box.trashed() == ["report.zip"])
        #expect(try run("/usr/bin/zipinfo", ["-1", zip.path]).contains("system.txt"))
    }
}
