import CallTapCore
import Detection
import Testing

@Test func bundledCatalogLoads() throws {
    let catalog = try AppCatalog.bundled()
    #expect(catalog.schema == 1)
    #expect(Set(catalog.apps.map(\.id)).count == catalog.apps.count, "duplicate ids")
}

/// Regression: the prototype listed "webkit.gpu" as infra, so Safari meetings were never detected.
@Test func safariAudioProcessIsNotInfra() throws {
    let catalog = try AppCatalog.bundled()
    let gpu = AudioProcessInfo(objectID: 1, pid: 100, parentPID: 1, bundleID: "com.apple.WebKit.GPU",
                               name: "Safari Graphics and Media", isUsingMic: true, isOutputting: true)
    #expect(!catalog.isInfra(gpu))
}

/// Chat apps with voice input must not start on mic alone (32 false recordings, 11-06 → 11-21).
@Test func chatAppsNeedOutput() throws {
    let catalog = try AppCatalog.bundled()
    for id in ["wechat", "whatsapp", "telegram", "feishu", "dingtalk"] {
        let entry = try #require(catalog.apps.first { $0.id == id })
        #expect(!entry.micAloneStarts, "\(id)")
    }
    #expect(catalog.apps.first { $0.id == "facetime" }?.micAloneStarts == true)
}

@Test func helperBundleIDsMapToTheirApp() throws {
    let catalog = try AppCatalog.bundled()
    #expect(catalog.entry(forBundleID: "us.zoom.xos")?.id == "zoom")
    #expect(catalog.entry(forBundleID: "com.microsoft.teams2.modulehost")?.id == "teams")
    #expect(catalog.entry(forBundleID: "com.example.unknown") == nil)
}

@Test func neverForThisAppRemovesEntry() throws {
    let catalog = try AppCatalog.bundled().merged(userApps: [], denied: ["wechat"])
    #expect(catalog.entry(forBundleID: "com.tencent.xinWeChat") == nil)
}

@Test func webRTCAssertionIsAMeetingHint() {
    let hint = MeetingHints.fromPowerAssertions([
        PowerAssertion(id: 7, type: "NoIdleSleepAssertion", name: "WebRTC has active PeerConnections"),
    ])
    #expect(hint == .meeting(source: .powerAssertion, detail: "WebRTC has active PeerConnections"))
    #expect(MeetingHints.fromPowerAssertions([PowerAssertion(id: 8, type: "NoDisplaySleepAssertion", name: "Video Wake Lock")])
            == .notAMeeting(source: .powerAssertion, detail: "Video Wake Lock"))
}

@Test func tuningKeepsPrototypeThresholds() {
    let t = DetectorTuning.default
    #expect(t.startConfirm == 1.5 && t.idleLimit == 6 && t.soundDB == -80)
    #expect(t.noRemoteSeconds == 90 && t.remoteGoneSeconds == 600)
}

/// Every chat app (voice messages, hold-to-talk) needs output to start, not just the ones named above.
@Test func everyChatAppNeedsOutput() throws {
    for entry in try AppCatalog.bundled().apps where entry.kind == .chat {
        #expect(!entry.micAloneStarts, "\(entry.id)")
    }
}

/// Browsers must use a helper-aware tap rule: `bundle` on com.google.Chrome taps the silent main process only.
@Test func browsersUseHelperAwareTapRules() throws {
    for entry in try AppCatalog.bundled().apps where entry.kind == .browser {
        #expect(entry.tapRule != .bundle, "\(entry.id)")
    }
}

@Test func bundleIDsAreOwnedOnce() throws {
    let ids = try AppCatalog.bundled().apps.flatMap(\.bundleIDs).map { $0.lowercased() }
    #expect(Set(ids).count == ids.count)
}
