import AppKit
import ApplicationServices
import CallTapCore
import CoreServices

/// Where calltap stands with macOS Automation (Apple Events) for one browser (§6.2 hint 2).
public enum AutomationPermission: Sendable, Equatable {
    case granted
    case denied
    /// The user was never asked; reading tabs would show the prompt.
    case notDetermined
    /// The browser is not running; macOS can only answer for a running app.
    case notRunning
    /// Not a browser calltap knows how to script, or an unexpected status.
    case unavailable(status: OSStatus)
}

/// Browser hint sources that need a permission; power assertions are always on.
public struct BrowserHintSources: Sendable, Equatable, Codable {
    /// Read every tab's URL through Apple Events (Automation permission per browser).
    public var appleEvents: Bool
    /// Read window titles and document URLs through Accessibility ("Better browser detection").
    public var accessibility: Bool

    public init(appleEvents: Bool = true, accessibility: Bool = false) {
        self.appleEvents = appleEvents
        self.accessibility = accessibility
    }
}

/// Reads tab URLs with raw Apple Events. `AESendMessage` is thread-safe,
/// unlike `NSAppleScript`, so this runs on the monitor's background queue.
enum BrowserScripting {
    /// Scripting terms for "URL of every tab of every window".
    struct Dialect: Sendable {
        let tabClass: FourCharCode
        let urlProperty: FourCharCode
    }

    /// Browsers with a tab dictionary. Firefox has none (Accessibility covers it).
    static let dialects: [String: Dialect] = {
        let chromium = Dialect(tabClass: fourCC("CrTb"), urlProperty: fourCC("URL "))
        return [
            "com.apple.Safari": Dialect(tabClass: fourCC("bTab"), urlProperty: fourCC("pURL")),
            "com.google.Chrome": chromium,
            "com.microsoft.edgemac": chromium,
            "com.brave.Browser": chromium,
            "company.thebrowser.Browser": chromium,
        ]
    }()

    /// Never shows a prompt (`askUserIfNeeded: false`) unless `ask` is true.
    static func permission(for bundleID: String, ask: Bool) -> AutomationPermission {
        guard dialects[bundleID] != nil else { return .unavailable(status: OSStatus(errAEEventNotHandled)) }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return .notRunning }
        var kind = AutomationPermissionGate.Kind.readTabs
        kind.ask = ask
        // Through the gate: the system call can block while a prompt is open.
        guard let status = AutomationPermissionGate.shared.statusBlocking(bundleID, kind, timeout: ask ? 300 : 2) else {
            return .unavailable(status: AutomationPermissionGate.noAnswer)
        }
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        case OSStatus(procNotFound): return .notRunning
        default: return .unavailable(status: status)
        }
    }

    /// URLs of all tabs in all windows; empty when anything fails. Call only after `permission` said `.granted`.
    static func tabURLs(bundleID: String) -> [String] {
        guard let dialect = dialects[bundleID] else { return [] }
        let windows = every(fourCC("cwin"), of: .null())
        let tabs = every(dialect.tabClass, of: windows)
        let urls = property(dialect.urlProperty, of: tabs)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
                                           targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(urls, forKeyword: keyDirectObject)
        // Belt and braces: never prompt from a background read, even if the preflight raced a settings change.
        let options: NSAppleEventDescriptor.SendOptions = [.waitForReply, .neverInteract,
                                                           .init(rawValue: UInt(kAEDoNotPromptForUserConsent))]
        guard let reply = try? event.sendEvent(options: options, timeout: 1.0),
              let result = reply.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        return strings(in: result)
    }

    private static func every(_ cls: FourCharCode, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        var all = FourCharCode(kAEAll).bigEndian
        return specifier(cls, form: FourCharCode(formAbsolutePosition), container: container,
                         data: NSAppleEventDescriptor(descriptorType: DescType(typeAbsoluteOrdinal), bytes: &all,
                                                      length: MemoryLayout<FourCharCode>.size)!)
    }

    private static func property(_ code: FourCharCode, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(FourCharCode(cProperty), form: FourCharCode(formPropertyID), container: container,
                  data: NSAppleEventDescriptor(typeCode: code))
    }

    private static func specifier(_ cls: FourCharCode, form: FourCharCode, container: NSAppleEventDescriptor,
                                  data: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let spec = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))!
        spec.setDescriptor(NSAppleEventDescriptor(typeCode: cls), forKeyword: AEKeyword(keyAEDesiredClass))
        spec.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        spec.setDescriptor(data, forKeyword: AEKeyword(keyAEKeyData))
        spec.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        return spec
    }

    /// Flattens the nested list (windows → tabs) the reply carries.
    private static func strings(in descriptor: NSAppleEventDescriptor) -> [String] {
        guard descriptor.descriptorType == DescType(typeAEList) else { return descriptor.stringValue.map { [$0] } ?? [] }
        guard descriptor.numberOfItems > 0 else { return [] }
        return (1...descriptor.numberOfItems).flatMap { index in
            descriptor.atIndex(index).map(strings) ?? []
        }
    }

    static func fourCC(_ string: String) -> FourCharCode {
        string.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }
}

/// Window titles and AX document URLs of one app (§6.2 hint 3), only when calltap is trusted for Accessibility.
enum BrowserAccessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func windows(of pid: pid_t) -> (titles: [String], documents: [String]) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return ([], []) }
        var titles: [String] = []
        var documents: [String] = []
        for window in windows {
            if let title = attribute(window, kAXTitleAttribute) { titles.append(title) }
            if let document = attribute(window, kAXDocumentAttribute) { documents.append(document) }
        }
        return (titles, documents)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
