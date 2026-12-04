import AppKit
import ApplicationServices

// axdrive: drives the running CallTap through the Accessibility API, for the
// manual UI pass in App/UITEST.md. See scripts/uitest/README.md.
//
//   tree [depth] [all]        dump every window (and the menu bar extra): role #id "title" =value
//   ids                       every identifier with role, one per line
//   dupes                     ids shared by actionable elements or leaked from a container onto its
//                             children, and controls without an id; exit 1 on a duplicate or leak
//   press <id> [title]        AXPress the element with this id (and title, when ids repeat)
//   tab <title>               press a Settings toolbar tab by its title
//   click <id>                post a real mouse click at the element's centre
//   action <id> [name]        list the element's AX actions, or perform one (AXIncrement, …)
//   showmenu <id>             open the element's context menu (AXShowMenu, else a right-click)
//   pick <title>              AXPress the open menu's item with this title
//   menu                      click the menu bar extra (opens or closes its window)
//   frame <id>                print x y width height (screen points, top-left origin)
//   move <id> <x> <y>         move a window (e.g. to put a known backdrop behind the prompt panel)
//   get <id> [attr]           print one attribute (default AXValue)
//   set <id> <value>          set AXValue (number when it parses as one)
//   search <text>             type into the window's search field
//   focus <id>                set AXFocused
//   select <id>               set AXSelected on a row
//   key <name|code> [mods]    post a key to CallTap: space return escape tab delete up down left right,
//                             a letter or punctuation (US layout), or a number = raw virtual key code;
//                             mods: cmd,shift,opt,ctrl
//   type <text>               post text as key events
//   wait <id> [seconds]       wait until the element exists (default 5 s); exit 1 on timeout
//   gone <id> [seconds]       wait until it no longer exists
//   windows                   list windows and sheets with their size
//   shot <prefix>             screenshot every CallTap window to <prefix>-<n>.png
//   frontmost                 name and window title of the frontmost app (e.g. System Settings)
let bundle = ProcessInfo.processInfo.environment["AXDRIVE_BUNDLE"] ?? "io.github.tinkpa.calltap"
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
    print("not running"); exit(2)
}
let pid = app.processIdentifier
let axApp = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(axApp, 3)

func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}
func str(_ e: AXUIElement, _ a: String) -> String { (attr(e, a) as? String) ?? "" }
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func title(_ e: AXUIElement) -> String {
    var t = str(e, kAXTitleAttribute)
    if t.isEmpty { t = str(e, kAXDescriptionAttribute) }
    return t
}
func describe(_ e: AXUIElement) -> String {
    let role = str(e, kAXRoleAttribute), id = str(e, kAXIdentifierAttribute)
    let t = title(e)
    var val = ""
    if let v = attr(e, kAXValueAttribute) { val = "\(v)".replacingOccurrences(of: "\n", with: " ") }
    if val.count > 70 { val = String(val.prefix(70)) + "…" }
    let en = (attr(e, kAXEnabledAttribute) as? Bool) == false ? " [disabled]" : ""
    let help = str(e, kAXHelpAttribute)
    return "\(role)\(id.isEmpty ? "" : " #\(id)")\(t.isEmpty ? "" : " \"\(t)\"")"
        + "\(val.isEmpty ? "" : " =\(val)")\(en)\(help.isEmpty ? "" : " ?\(help.prefix(60))")"
}
func walk(_ e: AXUIElement, _ d: Int, _ max: Int, _ visit: (AXUIElement, Int) -> Bool) {
    if !visit(e, d) || d >= max { return }
    for c in children(e) { walk(c, d + 1, max, visit) }
}
func roots() -> [AXUIElement] {
    var r = (attr(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    if let bar = attr(axApp, "AXExtrasMenuBar") { r.append(bar as! AXUIElement) }
    // An open context menu or pop-up menu hangs off the app, not a window.
    for c in children(axApp) where str(c, kAXRoleAttribute) == "AXMenu" { r.append(c) }
    return r
}
func all(_ match: (AXUIElement) -> Bool) -> [AXUIElement] {
    var hits: [AXUIElement] = []
    for r in roots() { walk(r, 0, 60) { e, _ in if match(e) { hits.append(e) }; return true } }
    return hits
}
func find(_ id: String, title t: String? = nil) -> AXUIElement? {
    all { str($0, kAXIdentifierAttribute) == id && (t == nil || title($0) == t) }.first
}
func need(_ id: String, title t: String? = nil) -> AXUIElement {
    guard let e = find(id, title: t) else { print("NOT FOUND \(id)"); exit(1) }
    return e
}
func center(_ e: AXUIElement) -> CGPoint? {
    guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt)
    AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return CGPoint(x: pt.x + sz.width / 2, y: pt.y + sz.height / 2)
}
let charCodes: [Character: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
    "j": 38, "k": 40, ".": 47, "n": 45, "m": 46, "/": 44, " ": 49, ",": 43]
let keyCodes: [String: CGKeyCode] = ["return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
                                     "left": 123, "right": 124, "down": 125, "up": 126, ",": 43]
let hid = ProcessInfo.processInfo.environment["AXDRIVE_HID"] == "1"
func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
    for down in [true, false] {
        let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        ev.flags = flags
        // AXDRIVE_HID=1 posts system-wide (to the key window), e.g. for an open panel.
        if hid { ev.post(tap: .cghidEventTap) } else { ev.postToPid(pid) }
        usleep(20_000)
    }
}
func waitFor(_ seconds: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if cond() { return true }; usleep(150_000) }
    return cond()
}
let actionable: Set<String> = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXSlider", "AXTextField",
                               "AXMenuButton", "AXRadioButton", "AXIncrementor", "AXLink", "AXSearchField",
                               "AXMenuItem", "AXComboBox", "AXTextArea", "AXSwitch", "AXRow", "AXDisclosureTriangle"]

let args = Array(CommandLine.arguments.dropFirst())
func arg(_ i: Int) -> String {
    guard i < args.count else { print("missing argument \(i)"); exit(2) }
    return args[i]
}
switch args.first ?? "" {
case "tree":
    let max = args.count > 1 ? Int(args[1]) ?? 30 : 30
    let everything = args.contains("all")
    for r in roots() { walk(r, 0, max) { e, d in
        let s = describe(e)
        if everything || !(s.hasPrefix("AXGroup") && !s.contains("#") && !s.contains("\"")) {
            print(String(repeating: "  ", count: d) + s)
        }
        return true } }
case "ids":
    for e in all({ !str($0, kAXIdentifierAttribute).isEmpty }) {
        print("\(str(e, kAXIdentifierAttribute))\t\(str(e, kAXRoleAttribute))\t\(title(e))")
    }
case "dupes":
    var seen: [String: [String]] = [:]
    // Every element with an id counts: a container id copied onto its children
    // shows up as static texts and images sharing one id.
    // SwiftUI names an Image by its SF Symbol ("circle.fill"); those are not ours.
    let ours = ["menu.", "prompt.", "library.", "session.", "toolbar.", "rename.", "detail.", "player",
                "transcript.", "settings.", "general.", "permission.", "apps.", "browsers.", "transcription.",
                "summary.", "hook.", "updates.", "advanced.", "legacyImport.", "onboarding."]
    func isOurs(_ id: String) -> Bool { ours.contains { id.hasPrefix($0) } }
    for e in all({
        let id = str($0, kAXIdentifierAttribute)
        return !id.isEmpty && str($0, kAXRoleAttribute) != "AXWindow"
            && (str($0, kAXRoleAttribute) != "AXImage" || isOurs(id))
    }) {
        seen[str(e, kAXIdentifierAttribute), default: []].append(describe(e))
    }
    // The same action in two open menus (a row's context menu and the toolbar's) is one control.
    let dupes = seen.filter { $0.value.count > 1 && !$0.value.allSatisfy { $0.hasPrefix("AXMenuItem") } }
        .sorted { $0.key < $1.key }
    for (id, list) in dupes { print("DUPLICATE \(id) ×\(list.count)"); list.forEach { print("    \($0)") } }
    // A container's identifier copied onto its children (SwiftUI does this for
    // a stack without `.accessibilityElement(children: .contain)`).
    var leaked = 0
    for r in roots() { walk(r, 0, 60) { e, _ in
        let id = str(e, kAXIdentifierAttribute)
        guard !id.isEmpty else { return true }
        var hit = false
        for c in children(e) { walk(c, 0, 30) { d, _ in
            if !hit && str(d, kAXIdentifierAttribute) == id { hit = true }
            return !hit } }
        if hit { leaked += 1; print("LEAKED \(id) onto a child of \(describe(e))") }
        return true } }
    // Actionable elements without an id are worth knowing about too.
    // Window chrome, the sidebar toggle, the Settings tabs, stepper arrows and a search field's own buttons are the system's.
    let systemSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
                                       "AXToolbarButton", "AXSearchField", "AXSecureTextField"]
    let anonymous = all { e in
        let role = str(e, kAXRoleAttribute)
        guard ["AXButton", "AXCheckBox", "AXPopUpButton", "AXSlider", "AXTextField", "AXMenuButton"].contains(role),
              str(e, kAXIdentifierAttribute).isEmpty, !systemSubroles.contains(str(e, kAXSubroleAttribute)),
              !["Hide Sidebar", "Show Sidebar", "Search", "cancel"].contains(title(e)) else { return false }
        if let p = attr(e, kAXParentAttribute), ["AXTextField", "AXSearchField", "AXSheet", "AXScrollBar", "AXIncrementor", "AXToolbar"].contains(str(p as! AXUIElement, kAXRoleAttribute)),
           role == "AXButton" { return false }
        // Untitled buttons directly in a window are its traffic lights.
        if role == "AXButton", title(e).isEmpty, let p = attr(e, kAXParentAttribute),
           str(p as! AXUIElement, kAXRoleAttribute) == "AXWindow" { return false }
        return true
    }
    for e in anonymous { print("NO ID \(describe(e))") }
    print("\(seen.count) ids, \(dupes.count) duplicated, \(leaked) leaked, \(anonymous.count) without id")
    exit(dupes.isEmpty && leaked == 0 ? 0 : 1)
case "press":
    let e = need(arg(1), title: args.count > 2 ? args[2] : nil)
    let err = AXUIElementPerformAction(e, kAXPressAction as CFString)
    print(err == .success ? "pressed \(args[1])" : "press failed \(err.rawValue) on \(describe(e))")
case "tab":
    // Settings toolbar tabs carry no identifier; press by title (localized).
    guard let b = all({ str($0, kAXRoleAttribute) == "AXButton" && title($0) == arg(1)
                        && attr($0, kAXParentAttribute).map { str($0 as! AXUIElement, kAXRoleAttribute) } == "AXToolbar" }).first
    else { print("NOT FOUND tab \(args[1])"); exit(1) }
    print(AXUIElementPerformAction(b, kAXPressAction as CFString) == .success ? "tab \(args[1])" : "tab press failed")
case "click":
    let e = need(arg(1))
    guard let c = center(e) else { print("no frame"); exit(1) }
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: c, mouseButton: .left)!.post(tap: .cghidEventTap)
        usleep(40_000)
    }
    print("clicked \(args[1]) at \(Int(c.x)),\(Int(c.y))")
case "action":
    // Any AX action, e.g. AXIncrement / AXDecrement on a slider; no name lists them.
    let e = need(arg(1))
    if args.count < 3 {
        var names: CFArray?
        AXUIElementCopyActionNames(e, &names)
        print((names as? [String] ?? []).joined(separator: " "))
    } else {
        let err = AXUIElementPerformAction(e, args[2] as CFString)
        print(err == .success ? "\(args[2]) done" : "\(args[2]) failed \(err.rawValue)")
    }
case "showmenu":
    // A row's context menu hangs off the AXRow around the identified content.
    var e = need(arg(1))
    var up: AXUIElement? = e
    while let u = up, str(u, kAXRoleAttribute) != "AXRow" { up = attr(u, kAXParentAttribute).map { $0 as! AXUIElement } }
    if let row = up { e = row }
    if AXUIElementPerformAction(e, kAXShowMenuAction as CFString) == .success { print("menu shown"); break }
    // SwiftUI list rows have no AXShowMenu: right-click them instead.
    guard let c = center(e) else { print("showmenu failed"); exit(1) }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: c, mouseButton: .right)!.post(tap: .cghidEventTap)
    usleep(100_000)
    for type in [CGEventType.rightMouseDown, .rightMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: c, mouseButton: .right)!.post(tap: .cghidEventTap)
        usleep(60_000)
    }
    print("right-clicked at \(Int(c.x)),\(Int(c.y))")
case "pick":
    let want = arg(1)
    guard let item = all({ str($0, kAXRoleAttribute) == "AXMenuItem" && (title($0) == want || str($0, kAXIdentifierAttribute) == want) }).first
    else { print("NOT FOUND menu item \(want)"); exit(1) }
    print(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? "picked \(want)" : "pick failed")
case "menu":
    guard let bar = attr(axApp, "AXExtrasMenuBar"), let item = children(bar as! AXUIElement).first
    else { print("no extras bar"); exit(1) }
    // AXPress only calls the button's action, which a SwiftUI MenuBarExtra(.window)
    // ignores on macOS 26+: move the pointer there and post a real click.
    guard let c = center(item) else { print("status item has no frame"); exit(1) }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: c, mouseButton: .left)!.post(tap: .cghidEventTap)
    usleep(300_000)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: c, mouseButton: .left)!.post(tap: .cghidEventTap)
        usleep(60_000)
    }
    print("menu clicked at \(Int(c.x)),\(Int(c.y))")
case "frame":
    let e = need(arg(1))
    var pt = CGPoint.zero, sz = CGSize.zero
    if let p = attr(e, kAXPositionAttribute) { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
    if let z = attr(e, kAXSizeAttribute) { AXValueGetValue(z as! AXValue, .cgSize, &sz) }
    print("\(Int(pt.x)) \(Int(pt.y)) \(Int(sz.width)) \(Int(sz.height))")
case "move":
    let e = need(arg(1))
    var pt = CGPoint(x: Double(arg(2)) ?? 0, y: Double(arg(3)) ?? 0)
    let v = AXValueCreate(.cgPoint, &pt)!
    print(AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v) == .success ? "moved" : "move failed")
case "get":
    let e = need(arg(1))
    let a = args.count > 2 ? args[2] : kAXValueAttribute
    print(attr(e, a).map { "\($0)" } ?? "<nil>")
case "set":
    let e = need(arg(1))
    let v: CFTypeRef = Double(arg(2)).map { $0 as CFNumber } ?? (args[2] as CFString)
    print(AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, v) == .success ? "set" : "set failed")
case "search":
    // The window's search field (SwiftUI `.searchable` takes no identifier).
    guard let field = all({ ["AXTextField", "AXSearchField"].contains(str($0, kAXRoleAttribute))
                            && str($0, kAXSubroleAttribute) == "AXSearchField" }).first
    else { print("NOT FOUND search field"); exit(1) }
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    let ok = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, arg(1) as CFString) == .success
    print(ok ? "searched \(args[1])" : "search failed")
case "focus":
    let e = need(arg(1))
    print(AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success ? "focused" : "focus failed")
case "select":
    // The id sits on the row's content; selection belongs to the enclosing AXRow.
    var e = need(arg(1))
    while str(e, kAXRoleAttribute) != "AXRow", let p = attr(e, kAXParentAttribute) { e = p as! AXUIElement }
    print(AXUIElementSetAttributeValue(e, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success ? "selected" : "select failed")
case "key":
    let name = arg(1)
    guard let code = keyCodes[name] ?? CGKeyCode(name) ?? (name.count == 1 ? charCodes[Character(name)] : nil) else { print("unknown key \(name)"); exit(2) }
    var flags: CGEventFlags = []
    for m in (args.count > 2 ? args[2] : "").split(separator: ",") {
        switch m { case "cmd": flags.insert(.maskCommand); case "shift": flags.insert(.maskShift)
        case "opt": flags.insert(.maskAlternate); case "ctrl": flags.insert(.maskControl); default: break }
    }
    postKey(code, flags: flags)
    print("key \(name)")
case "type":
    // US key codes for plain ASCII (text fields with formatters ignore
    // unicode-only events); anything else goes as a unicode string.
    for ch in arg(1) {
        let lower = Character(ch.lowercased())
        if let code = charCodes[lower] {
            postKey(code, flags: ch.isUppercase ? .maskShift : [])
            continue
        }
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
            var units = Array(String(ch).utf16)
            ev.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            if hid { ev.post(tap: .cghidEventTap) } else { ev.postToPid(pid) }
            usleep(15_000)
        }
    }
    print("typed")
case "wait":
    let id = arg(1), secs = args.count > 2 ? Double(args[2]) ?? 5 : 5
    if waitFor(secs, { find(id) != nil }) { print("found \(id)") } else { print("TIMEOUT \(id)"); exit(1) }
case "gone":
    let id = arg(1), secs = args.count > 2 ? Double(args[2]) ?? 5 : 5
    if waitFor(secs, { find(id) == nil }) { print("gone \(id)") } else { print("STILL THERE \(id)"); exit(1) }
case "windows":
    for w in (attr(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        var size = CGSize.zero
        if let s = attr(w, kAXSizeAttribute) { AXValueGetValue(s as! AXValue, .cgSize, &size) }
        print("\(describe(w)) \(Int(size.width))x\(Int(size.height)) subrole=\(str(w, kAXSubroleAttribute))")
        for c in children(w) where str(c, kAXRoleAttribute) == "AXSheet" { print("  sheet \(describe(c))") }
    }
case "shot":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var n = 0
    for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
        guard let id = w[kCGWindowNumber as String] as? Int, let b = w[kCGWindowBounds as String] as? [String: Double],
              (b["Height"] ?? 0) > 40 else { continue }
        let out = "\(arg(1))-\(n).png"; n += 1
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(id)", out]; try? p.run(); p.waitUntilExit()
        print("shot \(out) \(Int(b["Width"]!))x\(Int(b["Height"]!)) layer \(w[kCGWindowLayer as String] ?? 0)")
    }
case "frontmost":
    guard let front = NSWorkspace.shared.frontmostApplication else { print("none"); exit(1) }
    let fa = AXUIElementCreateApplication(front.processIdentifier)
    let win = (attr(fa, kAXFocusedWindowAttribute)).map { str($0 as! AXUIElement, kAXTitleAttribute) } ?? ""
    print("\(front.bundleIdentifier ?? "?")\t\(win)")
default:
    print("usage: see the comment at the top of scripts/uitest/axdrive.swift")
    exit(2)
}
