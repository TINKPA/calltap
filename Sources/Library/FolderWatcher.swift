import CallTapCore
import CoreServices
import Foundation
import os

/// Watches the library root with FSEvents and reports changes made by
/// someone else (Finder, a sync client, a second app instance, a script).
///
/// Only events that can change the session list count: a folder appearing,
/// disappearing or being renamed directly under the root, and a
/// `session.json` being written. Audio being written during a recording
/// fires constantly and is ignored. Writes the store made itself are
/// suppressed for a short window so the UI does not refresh twice.
final class FolderWatcher: @unchecked Sendable {
    /// How long one of our own writes masks the FSEvents echo of it.
    static let ownWriteWindow: TimeInterval = 2
    static let latency: CFTimeInterval = 0.3

    private let root: URL
    private let ownWrites = OwnWrites()
    private let onChange: @Sendable () -> Void
    /// The FSEvents stream; touched only under the lock.
    private let stream = OSAllocatedUnfairLock<FSEventStreamRef?>(uncheckedState: nil)
    private let queue = DispatchQueue(label: CallTapIdentityLabel.watcher, qos: .utility)

    init(root: URL, onChange: @escaping @Sendable () -> Void) {
        self.root = root
        self.onChange = onChange
    }

    deinit {
        stream.withLockUnchecked { stream in
            guard let s = stream else { return }
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
    }

    /// Starts watching if not already watching. Creates the root folder if it
    /// does not exist yet, since FSEvents cannot watch a missing path.
    func startIfNeeded() {
        stream.withLockUnchecked { stream in
            guard stream == nil else { return }
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard let realRoot = Self.realPath(root.path) else {
                Log.library.error("cannot watch library root: path does not resolve")
                return
            }
            let sink = Sink(root: realRoot, ownWrites: ownWrites, onChange: onChange)
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
                retain: { info in
                    guard let info else { return nil }
                    _ = Unmanaged<Sink>.fromOpaque(info).retain()
                    return info
                },
                release: { info in
                    guard let info else { return }
                    Unmanaged<Sink>.fromOpaque(info).release()
                },
                copyDescription: nil)
            let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagNoDefer)
            guard let created = FSEventStreamCreate(
                kCFAllocatorDefault, Self.callback, &context, [realRoot] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency, flags)
            else {
                Log.library.error("FSEventStreamCreate failed; external changes will not be noticed")
                return
            }
            FSEventStreamSetDispatchQueue(created, queue)
            FSEventStreamStart(created)
            stream = created
        }
    }

    /// Records that the store itself just changed `relativePath` (relative to the root).
    func noteOwnWrite(_ relativePath: String) {
        ownWrites.note(relativePath)
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info,
              let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]
        else { return }
        let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
        sink.handle(paths: list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
    }

    /// `realpath(3)`: resolves `/var` → `/private/var`, which FSEvents reports.
    /// (`URL.resolvingSymlinksInPath` strips `/private` instead, so it cannot be used.)
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Path of `path` relative to `root`, or nil when outside it. "" is the root itself.
    static func relative(_ path: String, to root: String) -> String? {
        let p = path.hasSuffix("/") ? String(path.dropLast()) : path
        if p == root { return "" }
        guard p.hasPrefix(root + "/") else { return nil }
        return String(p.dropFirst(root.count + 1))
    }

    /// Whether an event at `relativePath` can change the session list.
    static func isRelevant(relativePath: String, rootChanged: Bool) -> Bool {
        if rootChanged { return true }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        switch parts.count {
        case 1: return !parts[0].hasPrefix(".")
        case 2: return parts[1] == SessionStore.manifestName && !parts[0].hasPrefix(".")
        default: return false
        }
    }

    /// Receives FSEvents batches on the watcher queue. Retained by the stream.
    private final class Sink: Sendable {
        let root: String
        let ownWrites: OwnWrites
        let onChange: @Sendable () -> Void

        init(root: String, ownWrites: OwnWrites, onChange: @escaping @Sendable () -> Void) {
            self.root = root
            self.ownWrites = ownWrites
            self.onChange = onChange
        }

        func handle(paths: [String], flags: [FSEventStreamEventFlags]) {
            let relevant = zip(paths, flags).contains { path, flag in
                let rootChanged = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
                guard let rel = FolderWatcher.relative(path, to: root) else { return rootChanged }
                return FolderWatcher.isRelevant(relativePath: rel, rootChanged: rootChanged)
                    && (rootChanged || !ownWrites.isRecent(rel))
            }
            if relevant { onChange() }
        }
    }
}

/// Relative paths the store wrote recently, with when.
private final class OwnWrites: Sendable {
    private let entries = OSAllocatedUnfairLock(initialState: [String: Date]())

    func note(_ relativePath: String) {
        let now = Date()
        entries.withLock { entries in
            entries[relativePath] = now
            entries = entries.filter { now.timeIntervalSince($0.value) < FolderWatcher.ownWriteWindow }
        }
    }

    func isRecent(_ relativePath: String) -> Bool {
        entries.withLock { entries in
            entries[relativePath].map { Date().timeIntervalSince($0) < FolderWatcher.ownWriteWindow } ?? false
        }
    }
}

/// Dispatch queue labels, derived from the app identity.
enum CallTapIdentityLabel {
    static let watcher = CallTapIdentity.bundleIDPrefix + ".library.watcher"
    static let encoder = CallTapIdentity.bundleIDPrefix + ".library.encoder"
}
