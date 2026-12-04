import CallTapCore
import CoreAudio
import Detection
import Foundation
import Testing

@Suite struct TapTargetResolverTests {
    private let catalog = try! AppCatalog.bundled()

    private func entry(_ id: String) throws -> AppCatalog.Entry {
        try #require(catalog.apps.first { $0.id == id })
    }

    private func process(_ object: AudioObjectID, pid: pid_t, parent: pid_t = 1, _ bundleID: String,
                         name: String = "", mic: Bool = false, out: Bool = false) -> AudioProcessInfo {
        AudioProcessInfo(objectID: object, pid: pid, parentPID: parent, bundleID: bundleID, name: name,
                         isUsingMic: mic, isOutputting: out)
    }

    @Test func bundleRuleTakesTheAppAndItsDottedChildren() throws {
        let processes = [process(1, pid: 10, "us.zoom.xos"), process(2, pid: 11, "us.zoom.xos.helper"),
                         process(3, pid: 12, "us.zoom.xosother"), process(4, pid: 13, "com.apple.Music")]
        let members = TapTargetResolver.members(of: try entry("zoom"), in: processes)
        #expect(members.map(\.objectID) == [1, 2])
        #expect(TapTargetResolver.mainPID(of: try entry("zoom"), in: processes) == 10)
    }

    @Test func chromiumRuleTakesTheBrowsersChildren() throws {
        let processes = [process(1, pid: 900, "com.google.Chrome"),
                         process(2, pid: 901, parent: 900, "com.google.Chrome.helper", mic: true, out: true),
                         process(3, pid: 902, parent: 900, "", name: "Google Chrome Helper (Renderer)"),
                         process(4, pid: 903, parent: 1, "com.microsoft.edgemac.helper")]
        let members = TapTargetResolver.members(of: try entry("chrome"), in: processes)
        #expect(members.map(\.objectID) == [1, 2, 3])
    }

    @Test func chromiumMainPIDComesFromTheHelpersParentWhenTheMainProcessHasNoAudio() throws {
        let processes = [process(2, pid: 901, parent: 900, "com.google.Chrome.helper", mic: true, out: true)]
        let chrome = try entry("chrome")
        let target = try #require(TapTargetResolver.target(for: chrome, in: processes))
        #expect(target.pid == 900)
        #expect(target.objectIDs == [2])
        #expect(target.kind == .browser)
    }

    @Test func safariRuleTakesItsWebKitGPUProcessOnly() throws {
        let processes = [process(1, pid: 700, "com.apple.WebKit.GPU", name: "Safari Graphics and Media", mic: true, out: true),
                         process(2, pid: 701, "com.apple.WebKit.GPU", name: "Mail Graphics and Media", out: true)]
        let target = try #require(TapTargetResolver.activeTargets(in: AudioSnapshot(time: 0, processes: processes),
                                                                  catalog: catalog).first)
        #expect(target.catalogID == "safari")
        #expect(target.objectIDs == [1])
    }

    @Test func quietAppsAreNotRecordable() {
        let processes = [process(1, pid: 10, "us.zoom.xos")]
        #expect(TapTargetResolver.activeTargets(in: AudioSnapshot(time: 0, processes: processes), catalog: catalog).isEmpty)
    }

    @Test func aPinnedMainPIDPicksThatBrowserInstance() throws {
        let processes = [process(1, pid: 900, "com.google.Chrome"),
                         process(2, pid: 901, parent: 900, "com.google.Chrome.helper", out: true),
                         process(3, pid: 950, "com.google.Chrome"),
                         process(4, pid: 951, parent: 950, "com.google.Chrome.helper", mic: true, out: true)]
        let chrome = try entry("chrome")
        #expect(TapTargetResolver.members(of: chrome, in: processes).map(\.objectID) == [1, 2])
        #expect(TapTargetResolver.members(of: chrome, mainPID: 950, in: processes).map(\.objectID) == [3, 4])
    }

    @Test func currentObjectIDsFollowARestartAndFallBackWhenTheAppIsGone() {
        let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                                pid: 500, objectIDs: [42])
        let restarted = [process(43, pid: 501, "us.zoom.xos", mic: true, out: true)]
        #expect(TapTargetResolver.currentObjectIDs(for: target, catalog: catalog, processes: { restarted }) == [43])
        #expect(TapTargetResolver.currentObjectIDs(for: target, catalog: catalog, processes: { [] }) == [42])
        struct Unreadable: Error {}
        #expect(TapTargetResolver.currentObjectIDs(for: target, catalog: catalog,
                                                   processes: { throw Unreadable() }) == [42])
    }
}
