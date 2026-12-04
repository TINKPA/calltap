import CallTapCore
import Recording
import SwiftUI

/// What the prompt panel shows (§6.3).
struct PromptState: Equatable {
    enum Variant: Equatable {
        /// Ask mode: recording already runs; Keep / Don't record / Never, kept after `deadline`.
        case ask(deadline: Date)
        /// Auto mode: a passive notice that fades.
        case passive
        /// Manual mode: a call was detected; Record or not.
        case detected
    }

    var target: CallTarget
    var variant: Variant

    var title: String {
        let noun = CallNoun.of(target)
        return variant == .detected ? noun.detectedTitle(target.appName) : noun.recordingTitle(target.appName)
    }
}

struct PromptActions {
    var keep: () -> Void = {}
    var discard: () -> Void = {}
    var neverForApp: () -> Void = {}
    var record: () -> Void = {}
    var dismiss: () -> Void = {}
}

/// The small top-right panel, styled like a system notification banner.
struct PromptPanelView: View {
    let state: PromptState
    let actions: PromptActions
    /// Fixed time for snapshots; live panels use the timeline's clock.
    var now: Date?
    /// Draw an opaque background: offscreen snapshots cannot render glass or materials.
    var opaque = false

    static let width: CGFloat = 372

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: now != nil)) { context in
            content(now: now ?? context.date)
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                AppIconView(bundleID: state.target.bundleID, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("prompt.title")
                    Text(subtitle(now: now))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if case .ask(let deadline) = state.variant {
                    let left = max(0, deadline.timeIntervalSince(now))
                    ZStack {
                        CountdownRing(remaining: left / SessionController.askTimeout)
                        Text(String(Int(left.rounded(.up))))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                    }
                    .frame(width: 28, height: 28)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("Seconds until kept"))
                    .accessibilityValue(String(Int(left.rounded(.up))))
                    .accessibilityIdentifier("prompt.countdown")
                } else if state.variant == .passive {
                    Image(systemName: "record.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
            }
            buttons
        }
        .padding(14)
        .frame(width: Self.width)
        .modifier(PanelBackground(opaque: opaque))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("prompt.panel")
    }

    private func subtitle(now: Date) -> String {
        switch state.variant {
        case .ask: L("Recording started. It is kept unless you choose otherwise.")
        case .passive: L("Recording started. You can stop it from the menu bar.")
        case .detected: L("Not recording. Record to capture both sides.")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch state.variant {
        case .ask:
            HStack(spacing: 8) {
                Button(L("Never for This App"), action: actions.neverForApp)
                    .accessibilityIdentifier("prompt.never")
                Spacer()
                Button(L("Don't Record"), action: actions.discard)
                    .accessibilityIdentifier("prompt.discard")
                Button(L("Keep"), action: actions.keep)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("prompt.keep")
            }
            .controlSize(.regular)
        case .detected:
            HStack(spacing: 8) {
                Spacer()
                Button(L("Not Now"), action: actions.dismiss)
                    .accessibilityIdentifier("prompt.dismiss")
                Button(L("Record"), action: actions.record)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("prompt.record")
            }
        case .passive:
            EmptyView()
        }
    }
}

/// Liquid Glass on macOS 26+, the notification-banner material before.
private struct PanelBackground: ViewModifier {
    let opaque: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if opaque {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        }
    }
}
