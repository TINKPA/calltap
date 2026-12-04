import Darwin
import Dispatch
import Foundation
import os

/// One run of an external executable with the hook contract's plumbing:
/// its own process group (so a timeout also stops whatever the script started),
/// stdin fed from memory, stdout discarded, the tail of stderr kept.
///
/// Built on `posix_spawn` rather than `Process` because `Process` cannot put
/// the child in a new process group, and killing only the shell on timeout
/// would leave its children running with our stderr pipe open.
struct HookProcess: Sendable {
    struct Outcome: Sendable {
        /// Exit status, or 128 + signal number when the process was killed (the shell convention).
        var exitCode: Int32
        var stderrTail: Data
        var timedOut: Bool
    }

    var executable: URL
    var workingDirectory: URL
    var environment: [String: String]
    var stdin: Data
    var timeout: TimeInterval
    /// Time between SIGTERM and SIGKILL once the timeout fires.
    var killGrace: TimeInterval
    var stderrLimit: Int
    /// How long to keep reading stderr after the hook exits, for a background child that still holds it.
    var drainGrace: TimeInterval = 1

    func run() async throws -> Outcome {
        let stdinPipe = try PipePair.make()
        let stderrPipe = try PipePair.make()
        let pid: pid_t
        do {
            pid = try spawn(stdin: stdinPipe.read, stderr: stderrPipe.write)
        } catch {
            for fd in [stdinPipe.read, stdinPipe.write, stderrPipe.read, stderrPipe.write] { close(fd) }
            throw error
        }
        close(stdinPipe.read)
        close(stderrPipe.write)

        let stderr = TailReader(fd: stderrPipe.read, limit: stderrLimit)
        let stdinChannel = Self.feed(stdin, to: stdinPipe.write)
        // The watchdog runs on GCD, not the cooperative pool: when the pool is busy
        // (seen on 3-core CI runners) a Task.sleep can wake seconds late, and the
        // signals must not wait for it.
        let watchdog = Watchdog(pid: pid, timeout: timeout, killGrace: killGrace)
        let status = await withTaskCancellationHandler {
            await Self.waitForExit(pid)
        } onCancel: {
            kill(-pid, SIGTERM)
        }
        let timedOut = watchdog.leaderExited()
        if timedOut {
            // The leader may exit on SIGTERM while children that ignore it live on in its
            // group: wait for the watchdog to deliver the group's SIGKILL.
            await watchdog.finished()
        }
        // A background child may hold stdin open without reading it; stop writing either way.
        stdinChannel.close(flags: .stop)
        let tail = await stderr.finish(within: drainGrace)

        let signal = status & 0x7f
        let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        return Outcome(exitCode: code, stderrTail: tail, timedOut: timedOut)
    }

    private func spawn(stdin: Int32, stderr: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // New process group led by the child; close every descriptor not set up above;
        // default signal handling and an empty mask, whatever the app itself uses.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = [executable.path]
        let envp = environment.map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let result = withCStrings(argv) { argv in
            withCStrings(envp) { envp in
                posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
            }
        }
        guard result == 0 else { throw HookError.launchFailed(path: executable.path, code: result) }
        return pid
    }

    /// Writes `data` without blocking the caller. A hook that never reads its
    /// stdin, or exits early, must not stall or crash the app: EPIPE is
    /// reported instead of SIGPIPE and simply ends the write.
    private static func feed(_ data: Data, to fd: Int32) -> DispatchIO {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        let channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .global(qos: .utility)) { _ in close(fd) }
        let bytes = data.withUnsafeBytes { DispatchData(bytes: $0) }
        channel.write(offset: 0, data: bytes, queue: .global(qos: .utility)) { done, _, error in
            if done || error != 0 { channel.close(flags: error != 0 ? .stop : []) }
        }
        return channel
    }

    /// Reaps the child on a thread of its own; `waitpid` blocks, so it stays off the cooperative pool.
    private static func waitForExit(_ pid: pid_t) async -> Int32 {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                continuation.resume(returning: status)
            }
        }
    }
}

private enum PipePair {
    static func make() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw HookError.launchFailed(path: "pipe", code: errno) }
        // The app's ends must not leak into other children it spawns.
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return (fds[0], fds[1])
    }
}

/// Reads a descriptor to EOF, keeping only the last `limit` bytes.
private final class TailReader: Sendable {
    private struct State {
        var tail = Data()
        var finished = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let channel: DispatchIO

    init(fd: Int32, limit: Int) {
        channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .global(qos: .utility)) { _ in close(fd) }
        channel.setLimit(lowWater: 1)
        let state = self.state
        channel.read(offset: 0, length: .max, queue: .global(qos: .utility)) { done, data, _ in
            let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
                if let data, !data.isEmpty {
                    s.tail.append(contentsOf: data)
                    if s.tail.count > limit { s.tail = s.tail.suffix(limit) }
                }
                guard done else { return nil }
                s.finished = true
                defer { s.waiter = nil }
                return s.waiter
            }
            waiter?.resume()
        }
    }

    /// Waits for EOF at most `grace` seconds, then stops reading and returns what arrived.
    func finish(within grace: TimeInterval) async -> Data {
        let state = self.state
        // A GCD timer, like the watchdog's: a busy cooperative pool must not stretch the grace.
        let deadline = DispatchWorkItem {
            let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
                s.finished = true
                defer { s.waiter = nil }
                return s.waiter
            }
            waiter?.resume()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace, execute: deadline)
        await withCheckedContinuation { continuation in
            let ready = state.withLock { s -> Bool in
                if s.finished { return true }
                s.waiter = continuation
                return false
            }
            if ready { continuation.resume() }
        }
        deadline.cancel()
        channel.close(flags: .stop)
        return state.withLock { $0.tail }
    }
}

/// Calls `body` with a NULL-terminated C array of the strings, valid only inside `body`.
private func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
    let pointers = strings.map { strdup($0) } + [nil]
    defer { pointers.forEach { free($0) } }
    return body(pointers)
}

/// SIGTERM to the hook's process group at the timeout, then SIGKILL after the
/// grace period, repeated until the group is empty (a process forking while the
/// group is signalled can miss one signal). Timers run on a GCD queue.
private final class Watchdog: Sendable {
    private struct State {
        var fired = false
        var done = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let pid: pid_t
    private let killGrace: TimeInterval
    private let queue = DispatchQueue(label: "calltap.hook.watchdog")
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(pid: pid_t, timeout: TimeInterval, killGrace: TimeInterval) {
        self.pid = pid
        self.killGrace = killGrace
        queue.asyncAfter(deadline: .now() + timeout) { [self] in fire() }
    }

    private func fire() {
        let proceed = state.withLock { s -> Bool in
            guard !s.done else { return false }
            s.fired = true
            return true
        }
        guard proceed else { return }
        kill(-pid, SIGTERM)
        queue.asyncAfter(deadline: .now() + killGrace) { [self] in killGroup(attempt: 0) }
    }

    private func killGroup(attempt: Int) {
        let empty = kill(-pid, SIGKILL) == -1 && errno == ESRCH
        if empty || attempt >= 40 {
            let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.done = true
                defer { s.waiters = [] }
                return s.waiters
            }
            waiters.forEach { $0.resume() }
        } else {
            queue.asyncAfter(deadline: .now() + 0.05) { [self] in killGroup(attempt: attempt + 1) }
        }
    }

    /// Called once the leader has been reaped. Returns whether the timeout fired;
    /// if it did not, the watchdog is disarmed.
    func leaderExited() -> Bool {
        state.withLock { s in
            if s.fired { return true }
            s.done = true
            return false
        }
    }

    /// Resumes once the group's SIGKILL has been delivered.
    func finished() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { s -> Bool in
                if s.done { return true }
                s.waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }
}
