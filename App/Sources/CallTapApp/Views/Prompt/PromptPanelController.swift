import AppKit
import CallTapCore
import Recording
import SwiftUI

/// A borderless panel that floats above other windows without taking focus,
/// so answering it never pulls the user out of their call.
final class PromptPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        setAccessibilityIdentifier("prompt.window")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows and hides the prompt panel as the session state changes (§6.3).
@MainActor
final class PromptPanelController {
    /// How long the Auto-mode notice stays before fading.
    static let passiveSeconds: TimeInterval = 3
    /// Grace after the ask deadline before the panel answers Keep itself, in
    /// case the controller did not resolve the timeout.
    static let timeoutGrace: TimeInterval = 1

    private weak var model: AppModel?
    private var panel: PromptPanel?
    private var shown: PromptState?
    private var dismissedTarget: CallTarget?
    private var lastPassiveSession: UUID?
    private var hideTask: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
    }

    func update(for state: SessionController.State, mode: SessionController.Mode) {
        switch state {
        case .pending(let session):
            show(PromptState(target: session.target,
                             variant: .ask(deadline: session.startedAt.addingTimeInterval(SessionController.askTimeout))),
                 sessionID: session.id)
        case .recording(let session):
            if mode == .auto, lastPassiveSession != session.id, shown == nil {
                lastPassiveSession = session.id
                show(PromptState(target: session.target, variant: .passive), sessionID: session.id)
            } else if case .ask? = shown?.variant {
                hide()
            }
        case .detected(let target):
            if dismissedTarget != target { show(PromptState(target: target, variant: .detected), sessionID: nil) }
        default:
            dismissedTarget = nil
            hide()
        }
    }

    private func show(_ state: PromptState, sessionID: UUID?) {
        guard state != shown, let model else { return }
        shown = state
        let controller = model.controller
        let actions = PromptActions(
            keep: { [weak self] in controller.keep(); self?.hide() },
            discard: { [weak self] in controller.discard(); self?.hide() },
            neverForApp: { [weak self] in controller.neverForApp(); self?.hide() },
            record: { [weak self] in controller.startManually(target: state.target); self?.hide() },
            dismiss: { [weak self] in self?.dismissedTarget = state.target; self?.hide() })
        present(state, actions: actions)

        hideTask?.cancel()
        switch state.variant {
        case .passive:
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.passiveSeconds))
                guard !Task.isCancelled else { return }
                self?.fadeOut()
            }
        case .ask(let deadline):
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow + Self.timeoutGrace))
                guard !Task.isCancelled, let self, let model = self.model,
                      case .pending(let s) = model.controller.state, s.id == sessionID else { return }
                model.controller.keep()   // §6.3: no answer in 5 s → kept
                self.hide()
            }
        case .detected:
            hideTask = nil
        }
    }

    /// Shows the panel with a sample call, for checking its look on screen
    /// (`--demo-prompt ask|passive|detected`, see App/UITEST.md). Buttons only close it.
    func showDemo(_ variant: String) {
        let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                                pid: 0, objectIDs: [])
        let v: PromptState.Variant = switch variant {
        case "passive": .passive
        case "detected": .detected
        default: .ask(deadline: Date().addingTimeInterval(60))
        }
        let state = PromptState(target: target, variant: v)
        shown = state
        let close: () -> Void = { [weak self] in self?.hide() }
        present(state, actions: PromptActions(keep: close, discard: close, neverForApp: close, record: close,
                                              dismiss: close))
    }

    private func present(_ state: PromptState, actions: PromptActions) {
        let panel = self.panel ?? PromptPanel()
        self.panel = panel
        let host = NSHostingView(rootView: PromptPanelView(state: state, actions: actions))
        panel.contentView = host
        let size = host.fittingSize
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrame(NSRect(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 12,
                                  width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func fadeOut() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.6
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        })
    }

    private func hide() {
        hideTask?.cancel()
        hideTask = nil
        shown = nil
        panel?.orderOut(nil)
    }
}
