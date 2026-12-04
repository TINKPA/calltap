import AppKit
import SwiftUI

/// Icons of installed apps by bundle ID, cached. Call daemons map to the app
/// people recognise (FaceTime's audio runs in `avconferenced`).
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]
    private static let aliases = ["com.apple.avconferenced": "com.apple.FaceTime"]

    static func image(for bundleID: String) -> NSImage? {
        let id = aliases[bundleID] ?? bundleID
        if let cached = cache[id] { return cached }
        guard !id.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[id] = icon
        return icon
    }
}

/// An app's icon, or a neutral phone glyph when the app is not installed.
struct AppIconView: View {
    let bundleID: String
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let image = AppIcons.image(for: bundleID) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "phone.circle.fill")
                    .resizable()
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .padding(size * 0.06)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Permission state as a small coloured label: green check, red cross,
/// orange warning, grey for "not asked" and "not available".
struct StatusBadge: View {
    let status: PermissionStatus
    var label: String?

    var body: some View {
        Label {
            Text(label ?? Self.defaultLabel(status))
                .lineLimit(1)
                .fixedSize()
        } icon: {
            Image(systemName: Self.symbol(status))
                .foregroundStyle(Self.color(status))
        }
        .font(.callout)
        .foregroundStyle(Self.textColor(status))
        .accessibilityElement(children: .combine)
    }

    static func defaultLabel(_ s: PermissionStatus) -> String {
        switch s {
        case .allowed: L("Allowed")
        case .denied: L("Not allowed")
        case .notAsked: L("Not asked yet")
        case .needsCheck: L("Needs check")
        case .unknown: L("Unknown")
        case .unavailable: L("Not available")
        case .notDownloaded: L("Not downloaded")
        case .downloading: L("Downloading…")
        }
    }

    static func symbol(_ s: PermissionStatus) -> String {
        switch s {
        case .allowed: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notAsked: "circle.dashed"
        case .needsCheck: "exclamationmark.triangle.fill"
        case .unknown: "questionmark.circle.fill"
        case .unavailable: "minus.circle.fill"
        case .notDownloaded: "arrow.down.circle.fill"
        case .downloading: "arrow.down.circle"
        }
    }

    static func color(_ s: PermissionStatus) -> Color {
        switch s {
        case .allowed: .green
        case .denied: .red
        case .needsCheck, .unknown, .notDownloaded: .orange
        case .downloading: .accentColor
        case .notAsked, .unavailable: .secondary
        }
    }

    static func textColor(_ s: PermissionStatus) -> Color {
        switch s {
        case .notAsked, .unavailable: .secondary
        default: .primary
        }
    }
}

/// A horizontal peak meter for one track, like the input meter in System
/// Settings › Sound.
struct LevelMeter: View {
    let label: String
    let db: Double

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 30, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(.green.gradient)
                        .frame(width: geo.size.width * LevelScale.fraction(db))
                        .animation(.easeOut(duration: 0.25), value: db)
                }
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(db <= -120 ? L("Silent") : L("\(String(Int(db.rounded()))) dB"))
    }
}

/// The 5-second answer window in Ask mode, drawn as a ring that empties.
struct CountdownRing: View {
    /// 1 = full time left, 0 = time is up.
    let remaining: Double
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, remaining)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// A full-width menu item with the hover highlight of system menus, for the
/// `.window`-style menu bar extra (which has no native menu items).
struct MenuItemButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuItemBody(configuration: configuration)
    }

    private struct MenuItemBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovering && isEnabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
                }
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// Small section caption inside the menu, like "Recent" in the Wi-Fi menu.
struct MenuSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A determinate download bar with its percentage, or an indeterminate one
/// until the size is known ("Preparing…").
struct DownloadProgressBar: View {
    /// 0…1, or nil while the system has not reported a size yet.
    let fraction: Double?

    var body: some View {
        HStack(spacing: 8) {
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(Self.label(fraction))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Download progress"))
        .accessibilityValue(Self.label(fraction))
    }

    static func label(_ fraction: Double?) -> String {
        guard let fraction else { return L("Preparing…") }
        return min(1, max(0, fraction)).formatted(.percent.precision(.fractionLength(0)))
    }
}

extension View {
    /// Names a container for UI tests and assistive apps. A bare
    /// `accessibilityIdentifier` on a stack is copied onto every child,
    /// replacing the children's own identifiers (a footer button reported its
    /// page's id); `.contain` makes the container one element of its own.
    func accessibilityContainer(_ identifier: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
    }

    /// One element read as a whole (a label with its icon), with an identifier.
    func accessibilityCombined(_ identifier: String) -> some View {
        accessibilityElement(children: .combine).accessibilityIdentifier(identifier)
    }
}
