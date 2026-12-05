import CoreServices
import Foundation
import os
import Testing
@testable import Detection

/// The gate exists because the system call can block for hours while a
/// consent prompt is open; these tests stand in a check that blocks on demand.
@Suite struct AutomationPermissionGateTests {
    /// A check that blocks until `release()` and counts how often it was entered.
    final class BlockingCheck: Sendable {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let gate = DispatchSemaphore(value: 0)
        let answer: OSStatus
        init(answer: OSStatus = noErr) { self.answer = answer }
        func run(_: String, _: AutomationPermissionGate.Kind) -> OSStatus {
            calls.withLock { $0 += 1 }
            gate.wait()
            return answer
        }
        func release() { gate.signal() }
    }

    @Test func answersWhenTheSystemAnswers() async {
        let gate = AutomationPermissionGate { _, _ in OSStatus(errAEEventNotPermitted) }
        let status = await gate.status("com.example.browser", .any(ask: false), timeout: 2)
        #expect(status == OSStatus(errAEEventNotPermitted))
    }

    @Test func givesUpAfterTheDeadline() async {
        let check = BlockingCheck()
        let gate = AutomationPermissionGate(check: check.run)
        let started = ContinuousClock.now
        let status = await gate.status("com.example.browser", .any(ask: false), timeout: 0.2)
        #expect(status == nil)
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(gate.isPending("com.example.browser", .any(ask: false)))
        check.release()
    }

    @Test func aBlockedCheckIsNeverStartedTwice() async {
        let check = BlockingCheck()
        let gate = AutomationPermissionGate(check: check.run)
        // A periodic refresh while the prompt stays open: every read times out,
        // but only one system call is ever outstanding.
        for _ in 0..<20 {
            _ = await gate.status("com.example.browser", .any(ask: false), timeout: 0.02)
        }
        #expect(check.calls.withLock { $0 } == 1)
        check.release()
    }

    @Test func waitersStillWithinTheirDeadlineGetTheLateAnswer() async {
        let check = BlockingCheck(answer: noErr)
        let gate = AutomationPermissionGate(check: check.run)
        async let late = gate.status("com.example.browser", .any(ask: false), timeout: 5)
        try? await Task.sleep(for: .milliseconds(100))
        check.release()
        #expect(await late == noErr)
        #expect(!gate.isPending("com.example.browser", .any(ask: false)))
    }

    @Test func browsersAndKindsDoNotShareAFlight() async {
        let check = BlockingCheck()
        let gate = AutomationPermissionGate(check: check.run)
        _ = await gate.status("com.example.a", .any(ask: false), timeout: 0.05)
        _ = await gate.status("com.example.b", .any(ask: false), timeout: 0.05)
        _ = await gate.status("com.example.a", .readTabs, timeout: 0.05)
        #expect(check.calls.withLock { $0 } == 3)
        for _ in 0..<3 { check.release() }
    }

    @Test func blockingFormAlsoGivesUp() {
        let check = BlockingCheck()
        let gate = AutomationPermissionGate(check: check.run)
        #expect(gate.statusBlocking("com.example.browser", .readTabs, timeout: 0.1) == nil)
        check.release()
    }
}
