import CallTapCore
import Foundation
@testable import Hooks
import Testing

/// A temporary session folder (with a space in its name, like real ones) and a
/// helper that writes hook scripts next to it.
private struct Sandbox {
    let root: URL
    let sessionDir: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "calltap-hooktests-\(UUID().uuidString)")
        sessionDir = root.appending(path: "2026-01-01 0900 Zoom")
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
    }

    func script(_ body: String, executable: Bool = true, shebang: Bool = true) throws -> URL {
        let url = root.appending(path: "hook-\(UUID().uuidString).sh")
        try Data(((shebang ? "#!/bin/sh\n" : "") + body + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        return url
    }

    func read(_ name: String) throws -> String {
        try String(contentsOf: sessionDir.appending(path: name), encoding: .utf8)
    }
}

private func manifest() -> SessionManifest {
    SessionManifest(app: "Zoom", bundleID: "us.zoom.xos", startedAt: Date(timeIntervalSince1970: 1_767_258_000),
                    detection: DetectionInfo(mode: .auto, trigger: "output+mic"))
}

@Test func hookEnvironmentMatchesContract() {
    let id = UUID()
    let env = PostSessionHook.environment(sessionDir: URL(fileURLWithPath: "/tmp/s"), sessionID: id)
    #expect(env == ["CALLTAP_SESSION_DIR": "/tmp/s", "CALLTAP_SESSION_ID": id.uuidString,
                    "CALLTAP_EVENT": "session.finished"])
    #expect(PostSessionHook.timeoutSeconds == 120)
}

@Test func successGetsStdinEnvironmentAndWorkingDirectory() async throws {
    let box = try Sandbox()
    let hook = PostSessionHook(executable: try box.script("""
        cat > stdin.json
        pwd -P > cwd.txt
        printf '%s\\n%s\\n%s\\n%s\\n' "$CALLTAP_SESSION_DIR" "$CALLTAP_SESSION_ID" "$CALLTAP_EVENT" "$HOME" > env.txt
        echo "argc=$#" >> env.txt
        """))
    let m = manifest()
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: m)

    #expect(status.exitCode == 0)
    #expect(!status.timedOut)
    #expect(status.stderrTail.isEmpty)
    #expect(status.duration >= 0 && status.duration < 10)

    let stdin = try Data(contentsOf: box.sessionDir.appending(path: "stdin.json"))
    #expect(try SessionManifest.decoder.decode(SessionManifest.self, from: stdin) == m)
    #expect(stdin == (try SessionManifest.encoder.encode(m)))

    let cwd = try box.read("cwd.txt").trimmingCharacters(in: .newlines)
    #expect(URL(fileURLWithPath: cwd).resolvingSymlinksInPath() == box.sessionDir.resolvingSymlinksInPath())

    let env = try box.read("env.txt").split(separator: "\n").map(String.init)
    #expect(env == [box.sessionDir.path, m.id.uuidString, "session.finished",
                    ProcessInfo.processInfo.environment["HOME"] ?? "", "argc=0"])
}

@Test func failureReportsExitCodeAndStderr() async throws {
    let box = try Sandbox()
    let hook = PostSessionHook(executable: try box.script("echo 'copy failed: disk full' >&2; exit 3"))
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: manifest())
    #expect(status.exitCode == 3)
    #expect(status.stderrTail == "copy failed: disk full\n")
    #expect(!status.timedOut)
}

@Test func stderrKeepsOnlyTheLast4KB() async throws {
    let box = try Sandbox()
    // 20,000 bytes of "x" then a marker, written in many small pieces.
    let hook = PostSessionHook(executable: try box.script("""
        i=0; while [ $i -lt 200 ]; do printf '%0100d' 0 | tr 0 x >&2; i=$((i+1)); done
        printf 'END' >&2
        """))
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: manifest())
    #expect(status.exitCode == 0)
    #expect(status.stderrTail.utf8.count == PostSessionHook.stderrTailBytes)
    #expect(status.stderrTail.hasSuffix("xxxEND"))
}

@Test func stderrTailDropsASplitCharacter() {
    // "é" is C3 A9; a cut that keeps only A9 must not produce a replacement character.
    let data = Data([0xA9, 0x6F, 0x6B])
    #expect(PostSessionHook.decodeTail(data) == "ok")
    #expect(PostSessionHook.decodeTail(Data("通话".utf8)) == "通话")
}

@Test func timeoutStopsTheHookAndItsChildren() async throws {
    let box = try Sandbox()
    let marker = box.root.appending(path: "child-survived")
    let hook = PostSessionHook(executable: try box.script("""
        (sleep 2; touch '\(marker.path)') &
        echo started >&2
        sleep 30
        """), timeout: 0.5, killGrace: 1)
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: manifest())
    #expect(status.timedOut)
    #expect(status.exitCode == 128 + SIGTERM)
    #expect(status.duration < 5)
    #expect(status.stderrTail == "started\n")
    try await Task.sleep(for: .seconds(2.5))
    #expect(!FileManager.default.fileExists(atPath: marker.path), "the background child should be gone too")
}

@Test func timeoutEscalatesToKillWhenTermIsIgnored() async throws {
    let box = try Sandbox()
    let hook = PostSessionHook(executable: try box.script("trap '' TERM; sleep 30"), timeout: 0.3, killGrace: 0.3)
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: manifest())
    #expect(status.timedOut)
    #expect(status.exitCode == 128 + SIGKILL)
    #expect(status.duration < 5)
}

/// The script itself dies on SIGTERM, but a child that ignores it must still get SIGKILL.
@Test func timeoutKillsAChildThatOutlivesTheScript() async throws {
    let box = try Sandbox()
    let marker = box.root.appending(path: "stubborn-child-survived")
    let hook = PostSessionHook(executable: try box.script("""
        (trap '' TERM; sleep 2; touch '\(marker.path)') &
        sleep 30
        """), timeout: 0.3, killGrace: 0.5)
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: manifest())
    #expect(status.timedOut)
    #expect(status.exitCode == 128 + SIGTERM)
    try await Task.sleep(for: .seconds(2.5))
    #expect(!FileManager.default.fileExists(atPath: marker.path), "the child ignoring SIGTERM should be killed")
}

@Test func backgroundChildHoldingStderrDoesNotBlock() async throws {
    let box = try Sandbox()
    let finished = box.root.appending(path: "background-finished")
    let hook = PostSessionHook(executable: try box.script(
        "(sleep 10; touch '\(finished.path)') & echo done >&2; exit 0"))
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: manifest())
    #expect(status.exitCode == 0)
    #expect(!status.timedOut)
    // Returned without waiting for the background child, which still holds stderr.
    #expect(!FileManager.default.fileExists(atPath: finished.path))
    #expect(status.stderrTail == "done\n")
}

@Test func hookThatIgnoresLargeStdinStillFinishes() async throws {
    let box = try Sandbox()
    var big = manifest()
    big.tags = (0..<20_000).map { "tag-\($0)" } // well over a pipe buffer
    let hook = PostSessionHook(executable: try box.script("exit 0"))
    let status = try await hook.run(sessionDir: box.sessionDir, manifest: big)
    #expect(status.exitCode == 0)
    #expect(!status.timedOut)
}

@Test func validationExplainsWhatIsWrong() throws {
    let box = try Sandbox()
    let missing = box.root.appending(path: "nope.sh")
    #expect(throws: HookError.notFound(path: missing.path)) { try PostSessionHook(executable: missing).validate() }
    #expect(throws: HookError.isDirectory(path: box.sessionDir.path)) {
        try PostSessionHook(executable: box.sessionDir).validate()
    }
    let plain = try box.script("exit 0", executable: false)
    #expect(throws: HookError.notExecutable(path: plain.path)) { try PostSessionHook(executable: plain).validate() }
    #expect(HookError.notExecutable(path: plain.path).errorDescription?.contains("chmod +x") == true)
}

@Test func runRefusesAnInvalidHook() async throws {
    let box = try Sandbox()
    let plain = try box.script("exit 0", executable: false)
    await #expect(throws: HookError.notExecutable(path: plain.path)) {
        try await PostSessionHook(executable: plain).run(sessionDir: box.sessionDir, manifest: manifest())
    }
}

@Test func scriptWithoutShebangGetsAClearError() async throws {
    let box = try Sandbox()
    let script = try box.script("exit 0", shebang: false)
    await #expect(throws: HookError.launchFailed(path: script.path, code: ENOEXEC)) {
        try await PostSessionHook(executable: script).run(sessionDir: box.sessionDir, manifest: manifest())
    }
    #expect(HookError.launchFailed(path: script.path, code: ENOEXEC).errorDescription?.contains("#!") == true)
}

@Test func testRunUsesASampleSessionAndTheTestEvent() async throws {
    let box = try Sandbox()
    let out = box.root.appending(path: "test-run.txt")
    let hook = PostSessionHook(executable: try box.script("""
        {
          echo "$CALLTAP_EVENT"
          [ "$(pwd -P)" = "$(cd "$CALLTAP_SESSION_DIR" && pwd -P)" ] && echo cwd-ok
          [ -f session.json ] && [ -f transcript.md ] && [ -f summary.md ] && echo files-ok
          head -c 1 && echo
        } > '\(out.path)'
        """))
    let status = try await hook.testRun()
    #expect(status.exitCode == 0)
    let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n")
    #expect(lines == ["test", "cwd-ok", "files-ok", "{"])
}
