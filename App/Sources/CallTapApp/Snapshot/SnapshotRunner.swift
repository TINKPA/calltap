import AppKit
import CallTapCore
import Detection
import Recording
import SwiftUI

/// `--snapshot <dir>`: renders every screen in every permission state, light
/// and dark, English and Simplified Chinese, to PNGs, for looking at the UI
/// without clicking through it (App/UITEST.md).
///
/// The parent process starts one child per language (`-AppleLanguages` is
/// the only reliable way to switch the bundle's localization), then joins
/// each screen's four renders into one contact sheet in `<dir>/sheets/`.
/// Rendering uses an offscreen `NSWindow` + `NSHostingView` + `cacheDisplay`,
/// because `ImageRenderer` cannot draw AppKit-backed controls.
@MainActor
enum SnapshotRunner {
    static let languages = ["en", "zh-Hans"]
    static let appearances: [(name: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    struct Request {
        var directory: URL
        /// Set in a child process: render this language only.
        var language: String?

        init?(arguments: [String]) {
            guard let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count else { return nil }
            directory = URL(fileURLWithPath: (arguments[i + 1] as NSString).expandingTildeInPath, isDirectory: true)
            if let j = arguments.firstIndex(of: "--snapshot-language"), j + 1 < arguments.count {
                language = arguments[j + 1]
            }
        }
    }

    static func run(_ request: Request) {
        if let language = request.language {
            renderAll(into: request.directory.appendingPathComponent(language, isDirectory: true))
        } else {
            for language in languages { spawnChild(language: language, directory: request.directory) }
            makeContactSheets(in: request.directory)
            print("snapshots written to \(request.directory.path)")
        }
    }

    private static func spawnChild(language: String, directory: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        let locale = language == "en" ? "en_US" : "zh_CN"
        process.arguments = ["--snapshot", directory.path, "--snapshot-language", language,
                             "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            FileHandle.standardError.write(Data("could not start \(language) renderer: \(error)\n".utf8))
        }
    }

    // MARK: Screens

    private struct Screen {
        var name: String
        /// nil = the view's own fitting size.
        var size: CGSize?
        var view: AnyView
    }

    private static func renderAll(into dir: URL) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for screen in screens() {
            for (name, appearance) in appearances {
                let url = dir.appendingPathComponent("\(screen.name)-\(name).png")
                render(screen, appearance: NSAppearance(named: appearance)!, to: url)
            }
        }
        renderMenuBarIcons(into: dir)
    }

    private static func screens() -> [Screen] {
        var list: [Screen] = []
        let now = SampleData.now
        let good = SampleData.permissions(.allowed)
        let recent = Array(SampleData.items.prefix(5))

        // Menu bar extra
        func menu(_ name: String, _ state: MenuBarState, expanded: Bool = false) {
            list.append(Screen(name: "menu-\(name)", size: nil,
                               view: AnyView(MenuBarView(state: state, actions: MenuBarActions(),
                                                         recordListExpanded: expanded)
                                   .background(Color(nsColor: .windowBackgroundColor)))))
        }
        menu("listening", MenuBarState(status: .listening, recordable: [SampleData.zoom, SampleData.faceTime],
                                       recent: recent, now: now), expanded: true)
        menu("recording", MenuBarState(status: .recording(SampleData.zoom, startedAt: now.addingTimeInterval(-724)),
                                       remoteDB: -14, micDB: -27, recent: recent, now: now))
        menu("pending", MenuBarState(status: .pending(SampleData.faceTime, startedAt: now.addingTimeInterval(-2)),
                                     remoteDB: -30, micDB: -120, recent: recent, now: now))
        menu("detected", MenuBarState(status: .detected(SampleData.slack), mode: .manual, recent: recent, now: now))
        menu("paused-missing", MenuBarState(status: .paused,
                                            missing: SampleData.permissions(.denied).filter(\.blocksRecording),
                                            healthWarning: L("The other side is recording as silence. Check System Audio Recording."),
                                            recent: [], now: now))
        menu("empty-noapps", MenuBarState(status: .listening, mode: .auto, recent: [], now: now), expanded: true)

        // Prompt panel
        func prompt(_ name: String, _ state: PromptState) {
            list.append(Screen(name: "prompt-\(name)", size: nil,
                               view: AnyView(PromptPanelView(state: state, actions: PromptActions(), now: now, opaque: true)
                                   .padding(20)
                                   .background(Color(nsColor: .underPageBackgroundColor)))))
        }
        prompt("ask-meeting", PromptState(target: SampleData.zoom, variant: .ask(deadline: now.addingTimeInterval(3.2))))
        prompt("ask-call", PromptState(target: SampleData.faceTime, variant: .ask(deadline: now.addingTimeInterval(5))))
        prompt("ask-huddle", PromptState(target: SampleData.slack, variant: .ask(deadline: now.addingTimeInterval(1))))
        prompt("passive", PromptState(target: SampleData.zoom, variant: .passive))
        prompt("detected", PromptState(target: SampleData.chrome, variant: .detected))

        // Library
        let libSize = CGSize(width: 1000, height: 680)
        func library(_ name: String, items: [SessionListItem], selected: Int?, detail: SessionDetail?,
                     player: PlayerState = PlayerState()) {
            let selection = selected.map { items[$0].id }
            list.append(Screen(name: "library-\(name)", size: libSize, view: AnyView(
                LibraryView(items: items, selection: .constant(selection), search: .constant(""),
                            rowActions: { _ in SessionActions() }) {
                    if let selected, let detail {
                        SessionDetailView(item: items[selected], detail: detail, player: player,
                                          playerActions: PlayerActions())
                    } else {
                        ContentUnavailableView(L("No Recording Selected"), systemImage: "waveform",
                                               description: Text(L("Choose a recording in the sidebar.")))
                    }
                }
                .background(Color(nsColor: .windowBackgroundColor)))))
        }
        let items = SampleData.items
        let m = SampleData.manifests
        library("empty", items: [], selected: nil, detail: nil)
        library("detail", items: items, selected: 0,
                detail: SampleData.detail(m[0], transcript: SampleData.transcript, summary: SampleData.summary),
                player: PlayerState(isPlaying: true, currentTime: 22, duration: 57 * 60))
        library("processing", items: items, selected: 2, detail: SampleData.detail(m[2], transcript: nil, summary: nil),
                player: PlayerState(duration: 31 * 60))
        library("warnings", items: items, selected: 3,
                detail: SampleData.detail(m[3], transcript: SampleData.transcript, summary: nil),
                player: PlayerState(duration: 44 * 60, muted: [.mic]))
        library("failed-noaudio", items: items, selected: 4, detail: SampleData.detail(m[4], transcript: nil, summary: nil),
                player: PlayerState(available: []))
        list.append(Screen(name: "library-rename", size: nil, view: AnyView(
            RenameSheet(text: .constant("Q4 budget review"), cancel: {}, save: {})
                .background(Color(nsColor: .windowBackgroundColor)))))

        // Settings
        // Taller than the real window (which scrolls) so the whole pane is visible.
        func settings(_ name: String, _ view: some View, height: CGFloat = 820) {
            list.append(Screen(name: "settings-\(name)", size: CGSize(width: 640, height: height), view: AnyView(view)))
        }
        let s = SampleData.settings
        func item(_ items: [PermissionItem], _ kind: PermissionKind) -> PermissionItem? {
            items.first { $0.kind == kind }
        }
        let browsers = { (items: [PermissionItem]) in
            items.filter { if case .automation = $0.kind { true } else { false } }
        }
        settings("general", GeneralPane(settings: .constant(s), launchAtLogin: item(good, .launchAtLogin),
                                        setLaunchAtLogin: { _ in }, openLoginItems: {}, chooseFolder: {},
                                        revealFolder: {}))
        settings("general-switch", GeneralPane(settings: .constant(s), launchAtLogin: item(good, .launchAtLogin),
                                                setLaunchAtLogin: { _ in }, openLoginItems: {}, chooseFolder: {},
                                                revealFolder: {}, libraryChangePending: true))
        settings("general-approval", GeneralPane(settings: .constant(s),
                                                 launchAtLogin: item(SampleData.permissions(.denied), .launchAtLogin),
                                                 setLaunchAtLogin: { _ in }, openLoginItems: {}, chooseFolder: {},
                                                 revealFolder: {}))
        for preset in SampleData.PermissionPreset.allCases {
            settings("permissions-\(preset.rawValue)",
                     PermissionsPane(items: SampleData.permissions(preset), perform: { _, _ in }), height: 1500)
        }
        // Right after asking for notifications: macOS reports denied while its banner is open.
        var asked = SampleData.permissions(.fresh)
        if let i = asked.firstIndex(where: { $0.kind == .notifications }) {
            asked[i].status = .denied
            asked[i].actions = [.openSettings]
            asked[i].detail = PermissionCenter.notificationsAskedHint
        }
        settings("permissions-notificationsAsked", PermissionsPane(items: asked, perform: { _, _ in }), height: 1500)
        let catalog = AppCatalog.bundledOrEmpty.apps
        settings("apps", AppsPane(settings: .constant(s), catalogApps: catalog, addApp: {}), height: 1400)
        for preset in [SampleData.PermissionPreset.allowed, .denied] {
            let items = SampleData.permissions(preset)
            var bs = s
            bs.browserAccessibilityHints = preset == .denied
            settings("browsers-\(preset.rawValue)",
                     BrowsersPane(settings: .constant(bs), browserItems: browsers(items),
                                  accessibilityItem: item(items, .accessibility), perform: { _, _ in }))
        }
        for preset in SampleData.PermissionPreset.allCases {
            let items = SampleData.permissions(preset)
            settings("transcription-\(preset.rawValue)",
                     TranscriptionPane(settings: .constant(s), locales: TranscriptionLocales.fallback,
                                       modelItem: item(items, .speechModel),
                                       speechItem: item(items, .speechRecognition), perform: { _, _ in }))
        }
        for preset in [SampleData.PermissionPreset.allowed, .fresh, .edge] {
            settings("summary-\(preset.rawValue)",
                     SummaryPane(settings: .constant(s), intelligenceItem: item(SampleData.permissions(preset),
                                                                                .appleIntelligence),
                                 perform: { _, _ in }))
        }
        let hookOK = HookStatus(exitCode: 0, stderrTail: "", duration: 0.4, timedOut: false, ranAt: now)
        let hookBad = HookStatus(exitCode: 2, stderrTail: "cp: /Volumes/Backup: No such file or directory\n",
                                 duration: 1.2, timedOut: false, ranAt: now)
        settings("hook-none", HookPane(hookPath: nil, test: .idle, choose: {}, remove: {}, reveal: {}, runTest: {}))
        settings("hook-passed", HookPane(hookPath: s.hookPath, test: .finished(hookOK), choose: {}, remove: {},
                                         reveal: {}, runTest: {}))
        settings("hook-failed", HookPane(hookPath: s.hookPath, test: .finished(hookBad), choose: {}, remove: {},
                                         reveal: {}, runTest: {}))
        settings("updates", UpdatesPane(version: "0.1.0 (1)", automaticChecks: true, lastCheck: now, error: nil,
                                        setAutomaticChecks: { _ in }, checkNow: {}))
        settings("advanced", AdvancedPane(tuning: .constant(.default)))
        settings("advanced-exporting", AdvancedPane(tuning: .constant(.default), exporting: true))

        // Import from the prototype
        func legacy(_ name: String, _ phase: LegacyImportPhase, other: Bool = true) {
            let state = LegacyImportState(folder: URL(fileURLWithPath: NSHomeDirectory() + "/CallTap/recordings"),
                                          phase: phase, isOtherFolder: other)
            list.append(Screen(name: "import-\(name)", size: nil, view: AnyView(
                LegacyImportSheet(state: state, actions: LegacyImportActions())
                    .background(Color(nsColor: .windowBackgroundColor)))))
        }
        legacy("preview", .preview(LegacyImportPreview(importable: 128, alreadyImported: 3)))
        legacy("preview-library", .preview(LegacyImportPreview(importable: 1, alreadyImported: 0)), other: false)
        legacy("empty", .preview(LegacyImportPreview(importable: 0, alreadyImported: 0)))
        legacy("importing", .importing)
        legacy("finished-switched", .finished(LegacyImportResult(imported: 128, alreadyImported: 3, skipped: 0)))
        legacy("finished-skipped", .finished(LegacyImportResult(imported: 12, alreadyImported: 0, skipped: 2)),
               other: false)
        legacy("failed", .failed("The folder “recordings” could not be opened because you don’t have permission to view it."))

        // Onboarding
        func onboarding(_ name: String, _ state: OnboardingState) {
            list.append(Screen(name: "onboarding-\(name)", size: nil, view: AnyView(
                OnboardingView(state: state, actions: OnboardingActions())
                    .background(Color(nsColor: .windowBackgroundColor)))))
        }
        let fresh = SampleData.permissions(.fresh)
        var base = OnboardingState(permissions: fresh, libraryPath: s.libraryPath, locale: "en-US",
                                   locales: TranscriptionLocales.fallback)
        for step in OnboardingStep.allCases {
            base.step = step
            onboarding(step.identifier, base)
        }
        base.step = .consent
        base.consentAcknowledged = true
        onboarding("consent-checked", base)
        base.step = .microphone
        base.permissions = good
        onboarding("microphone-allowed", base)
        base.step = .systemAudio
        base.selfTestRunning = true
        onboarding("systemAudio-running", base)
        base.selfTestRunning = false
        for (name, outcome) in [("passed", SelfTestRecord.Outcome.passed(peakDB: -38)), ("silent", .silent),
                                ("failed", .failed(message: "The audio device could not start."))] {
            base.lastSelfTest = SelfTestRecord(outcome: outcome, date: now)
            onboarding("systemAudio-\(name)", base)
        }
        base.step = .transcription
        base.permissions = SampleData.permissions(.edge)
        onboarding("transcription-downloading", base)
        base.step = .done
        base.permissions = good
        base.automaticUpdates = true
        onboarding("done-allowed", base)
        return list
    }

    // MARK: Rendering

    private static func render(_ screen: Screen, appearance: NSAppearance, to url: URL) {
        let host = NSHostingView(rootView: screen.view)
        host.appearance = appearance
        let size = screen.size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = appearance
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        // Let lists and forms build their AppKit rows before drawing.
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.close()
    }

    private static func renderMenuBarIcons(into dir: URL) {
        let states: [(String, LiveStatus)] = [
            ("paused", .paused), ("listening", .listening), ("detected", .detected(SampleData.zoom)),
            ("recording", .recording(SampleData.zoom, startedAt: SampleData.now)),
        ]
        for (name, status) in states {
            let icon = MenuBarLabel.icon(status)
            let size = NSSize(width: 44, height: 44)
            let image = NSImage(size: size, flipped: false) { rect in
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
                let tinted = icon.isTemplate ? icon.tinted(.labelColor) : icon
                tinted.draw(in: rect.insetBy(dx: 8, dy: 8))
                return true
            }
            if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: dir.appendingPathComponent("menubar-icon-\(name).png"))
            }
        }
    }

    // MARK: Contact sheets

    /// One image per screen: English light | dark on top, Chinese light | dark below.
    private static func makeContactSheets(in dir: URL) {
        let sheets = dir.appendingPathComponent("sheets", isDirectory: true)
        try? FileManager.default.createDirectory(at: sheets, withIntermediateDirectories: true)
        let english = dir.appendingPathComponent(languages[0])
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: english.path)) ?? [])
            .filter { $0.hasSuffix("-light.png") }
            .map { String($0.dropLast("-light.png".count)) }
        for name in names.sorted() {
            let cells = languages.flatMap { lang in
                appearances.map { NSImage(contentsOf: dir.appendingPathComponent("\(lang)/\(name)-\($0.name).png")) }
            }
            let images = cells.compactMap { $0 }
            guard images.count == cells.count, let first = images.first else { continue }
            let w = images.map(\.size.width).max() ?? first.size.width
            let h = images.map(\.size.height).max() ?? first.size.height
            let gap: CGFloat = 12
            let size = NSSize(width: w * 2 + gap * 3, height: h * 2 + gap * 3)
            let sheet = NSImage(size: size, flipped: true) { _ in
                NSColor.gray.setFill()
                NSRect(origin: .zero, size: size).fill()
                for (i, image) in images.enumerated() {
                    let origin = NSPoint(x: gap + CGFloat(i % 2) * (w + gap), y: gap + CGFloat(i / 2) * (h + gap))
                    image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver,
                               fraction: 1, respectFlipped: true, hints: nil)
                }
                return true
            }
            if let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: sheets.appendingPathComponent("\(name).png"))
            }
        }
    }
}

private extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let copy = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return copy
    }
}
