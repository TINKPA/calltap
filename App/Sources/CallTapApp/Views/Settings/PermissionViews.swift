import SwiftUI

/// One permission: icon, name, why CallTap needs it, its real state and the
/// one or two actions that fix it.
struct PermissionRow: View {
    let item: PermissionItem
    let perform: (PermissionAction) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PermissionIcon(item: item)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                Text(item.reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = item.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(item.status == .allowed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if item.status == .downloading {
                    DownloadProgressBar(fraction: item.progress)
                        .padding(.top, 3)
                        .accessibilityIdentifier("permission.\(item.id).progress")
                }
                if !item.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(item.actions, id: \.self) { action in
                            Button(Self.title(action, item: item)) { perform(action) }
                                .controlSize(.small)
                                .accessibilityIdentifier("permission.\(item.id).\(Self.identifier(action))")
                        }
                    }
                    .padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            StatusBadge(status: item.status, label: item.statusLabel)
                .accessibilityIdentifier("permission.\(item.id).status")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permission.\(item.id)")
    }

    static func title(_ action: PermissionAction, item: PermissionItem) -> String {
        switch action {
        case .request: item.kind == .launchAtLogin ? L("Turn On") : L("Allow…")
        case .openSettings: L("Open System Settings")
        case .runTest: L("Run Test")
        case .download: L("Download")
        case .openApp:
            L("Open \(KnownBrowser.all.first { $0.id == item.iconBundleID }?.name ?? L("Browser"))")
        }
    }

    static func identifier(_ action: PermissionAction) -> String {
        switch action {
        case .request: "request"
        case .openSettings: "openSettings"
        case .runTest: "runTest"
        case .download: "download"
        case .openApp: "openApp"
        }
    }
}

/// System Settings–style icon: a white glyph on a rounded square in a
/// system colour, or the app's own icon for per-app permissions.
struct PermissionIcon: View {
    let item: PermissionItem
    var size: CGFloat = 26

    var body: some View {
        Group {
            if let bundleID = item.iconBundleID {
                AppIconView(bundleID: bundleID, size: size)
            } else if let symbol = item.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Self.tint(item.kind).gradient,
                                in: RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    static func tint(_ kind: PermissionKind) -> Color {
        switch kind {
        case .microphone: .orange
        case .systemAudio: .red
        case .notifications: .red
        case .speechRecognition: .gray
        case .automation: .blue
        case .accessibility: .blue
        case .launchAtLogin: .gray
        case .speechModel: .indigo
        case .appleIntelligence: .purple
        }
    }
}

/// Settings › Permissions: every permission, grouped by how much CallTap needs it.
struct PermissionsPane: View {
    let items: [PermissionItem]
    var actionError: String?
    let perform: (PermissionAction, PermissionKind) -> Void

    var body: some View {
        Form {
            if let actionError {
                Section {
                    Label(actionError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            group(.required, header: L("Required to record"))
            group(.recommended, header: L("Recommended"))
            group(.optional, header: L("Only for features you turn on"))
            Section {
                Text(L("CallTap checks again whenever you come back to it and every 2 seconds while this window is open."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.permissions")
    }

    @ViewBuilder
    private func group(_ requirement: PermissionRequirement, header: String) -> some View {
        let rows = items.filter { $0.requirement == requirement }
        if !rows.isEmpty {
            Section(header) {
                ForEach(rows) { item in
                    PermissionRow(item: item) { perform($0, item.kind) }
                }
            }
        }
    }
}
