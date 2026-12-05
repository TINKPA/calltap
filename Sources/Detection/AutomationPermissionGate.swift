import CallTapCore
import CoreServices
import Foundation
import os

/// The one way calltap asks macOS whether it may send Apple Events to a browser.
///
/// `AEDeterminePermissionToAutomateTarget` can block for as long as a consent
/// prompt for that browser is open, even when called with `ask: false`
/// (macOS 27: observed for hours). Called from Swift concurrency, every
/// periodic permission read parked one cooperative thread until the pool ran
/// dry and the app stopped reacting to calls. So every check here:
/// - runs on its own GCD queue, never on the cooperative pool;
/// - is single-flight per browser and kind: while one call is still blocked,
///   later callers wait on that same call instead of starting another;
/// - is given up on after a deadline: the caller gets `nil` and moves on,
///   and the blocked call finishes (or not) on its own.
public final class AutomationPermissionGate: Sendable {
    public static let shared = AutomationPermissionGate()

    /// What callers get when macOS has not answered by the deadline.
    public static let noAnswer = OSStatus(errAETimeout)

    public struct Kind: Sendable, Hashable {
        public var eventClass: AEEventClass
        public var eventID: AEEventID
        public var ask: Bool
        public init(eventClass: AEEventClass, eventID: AEEventID, ask: Bool) {
            self.eventClass = eventClass
            self.eventID = eventID
            self.ask = ask
        }
        /// Any event: what the Permissions screen reads and requests.
        public static func any(ask: Bool) -> Kind { Kind(eventClass: typeWildCard, eventID: typeWildCard, ask: ask) }
        /// Reading tab URLs: what browser hints need.
        public static let readTabs = Kind(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData), ask: false)
    }

    private struct Key: Hashable { var bundleID: String; var kind: Kind }

    /// Resumes its callback at most once: whichever of answer or deadline comes first.
    private final class Waiter: Sendable {
        private let done = OSAllocatedUnfairLock(initialState: false)
        private let callback: @Sendable (OSStatus?) -> Void
        init(_ callback: @escaping @Sendable (OSStatus?) -> Void) { self.callback = callback }
        func finish(_ status: OSStatus?) {
            let first = done.withLock { finished in
                defer { finished = true }
                return !finished
            }
            if first { callback(status) }
        }
    }

    private let queue = DispatchQueue(label: CallTapIdentity.bundleIDPrefix + ".automation-check",
                                      qos: .userInitiated, attributes: .concurrent)
    private let inFlight = OSAllocatedUnfairLock(initialState: [Key: [Waiter]]())
    private let check: @Sendable (String, Kind) -> OSStatus

    /// `check` stands in for the system call in tests.
    public init(check: (@Sendable (String, Kind) -> OSStatus)? = nil) {
        self.check = check ?? { bundleID, kind in
            let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
            guard let address = target.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(address, kind.eventClass, kind.eventID, kind.ask)
        }
    }

    /// The raw status, or `nil` when macOS did not answer within `timeout`.
    public func status(_ bundleID: String, _ kind: Kind, timeout: TimeInterval) async -> OSStatus? {
        await withCheckedContinuation { (done: CheckedContinuation<OSStatus?, Never>) in
            submit(bundleID, kind, timeout: timeout) { done.resume(returning: $0) }
        }
    }

    /// Blocking form for code already on its own GCD queue (browser hints).
    public func statusBlocking(_ bundleID: String, _ kind: Kind, timeout: TimeInterval) -> OSStatus? {
        let box = OSAllocatedUnfairLock<OSStatus?>(initialState: nil)
        let signal = DispatchSemaphore(value: 0)
        submit(bundleID, kind, timeout: timeout) { status in
            box.withLock { $0 = status }
            signal.signal()
        }
        signal.wait()
        return box.withLock { $0 }
    }

    /// Whether a check for this browser and kind is still waiting on macOS.
    public func isPending(_ bundleID: String, _ kind: Kind) -> Bool {
        inFlight.withLock { $0[Key(bundleID: bundleID, kind: kind)] != nil }
    }

    private func submit(_ bundleID: String, _ kind: Kind, timeout: TimeInterval,
                        _ callback: @escaping @Sendable (OSStatus?) -> Void) {
        let key = Key(bundleID: bundleID, kind: kind)
        let waiter = Waiter(callback)
        let first = inFlight.withLock { table in
            let isFirst = table[key] == nil
            table[key, default: []].append(waiter)
            return isFirst
        }
        queue.asyncAfter(deadline: .now() + timeout) { waiter.finish(nil) }
        guard first else { return }
        let check = self.check
        queue.async { [inFlight] in
            let status = check(bundleID, kind)
            let waiters = inFlight.withLock { $0.removeValue(forKey: key) ?? [] }
            for w in waiters { w.finish(status) }
        }
    }
}
