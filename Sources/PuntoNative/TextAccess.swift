import AppKit
import ApplicationServices
import Carbon

struct TextEditReadback {
    let start: Int
    let before: String
    let after: String

    init?(value: String, start: Int, before: String, after: String) {
        guard before != after, Self.matches(before, in: value, at: start) else { return nil }
        self.start = start
        self.before = before
        self.after = after
    }

    func confirms(_ value: String) -> Bool {
        Self.matches(after, in: value, at: start) && !Self.matches(before, in: value, at: start)
    }

    private static func matches(_ text: String, in value: String, at start: Int) -> Bool {
        let value = value as NSString
        let length = text.utf16.count
        guard start >= 0, start <= value.length, length <= value.length - start else { return false }
        return value.substring(with: NSRange(location: start, length: length))
            .replacingOccurrences(of: "\u{00a0}", with: " ") == text.replacingOccurrences(of: "\u{00a0}", with: " ")
    }
}

/// AX is additional evidence, not a prerequisite for observing physical typing.
/// Some web editors expose their focused field only after accessibility is enabled.
struct Focus {
    let pid: pid_t
    let element: AXUIElement?
    let window: AXUIElement?
    let appID: String
    private static var enabledApps: Set<pid_t> = []
    private static let spotlightAppIDs: Set<String> = ["com.apple.Spotlight", "com.apple.campo"]
    private static func focusedSpotlight() -> NSRunningApplication? {
        let system = AXUIElementCreateSystemWide()
        var raw: CFTypeRef?
        var pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID(),
              AXUIElementGetPid(raw as! AXUIElement, &pid) == .success,
              let app = NSRunningApplication(processIdentifier:pid),
              spotlightAppIDs.contains(app.bundleIdentifier ?? "") else { return nil }
        return app
    }
    static func current(preferSpotlight: Bool = false) -> Focus? {
        // The Spotlight overlay can receive keys while the previous app stays frontmost.
        let spotlight = preferSpotlight ? focusedSpotlight() : nil
        guard let app = spotlight ?? NSWorkspace.shared.frontmostApplication else { return nil }
        let timeout: Float = spotlight == nil ? 0.005 : 0.025
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, timeout)
        if enabledApps.insert(app.processIdentifier).inserted {
            // Electron exposes its renderer's native accessibility tree on request.
            _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        func elementAttribute(_ name: String) -> AXUIElement? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, name as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let value = raw as! AXUIElement
            AXUIElementSetMessagingTimeout(value, timeout)
            return value
        }
        return Focus(pid: app.processIdentifier, element: elementAttribute(kAXFocusedUIElementAttribute),
                     window: elementAttribute(kAXFocusedWindowAttribute), appID: app.bundleIdentifier ?? "")
    }
    func attribute(_ name: String) -> CFTypeRef? {
        guard let element else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }
    var secure: Bool { (attribute(kAXSubroleAttribute) as? String) == kAXSecureTextFieldSubrole }
    var selected: String? { attribute(kAXSelectedTextAttribute) as? String }
    var value: String? { attribute(kAXValueAttribute) as? String }
    var range: CFRange? {
        guard let raw = attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return range
    }
    var spotlightSearch: Bool {
        appID == "com.apple.Spotlight" ||
            (appID == "com.apple.campo" && (attribute(kAXIdentifierAttribute) as? String) == "SpotlightSearchField")
    }
    func setSelection(_ selection: CFRange) -> Bool {
        var selection = selection
        guard let element, let value = AXValueCreate(.cfRange, &selection) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }
    func selectTypedTail(_ text: String, preserving suffix: String = "") -> CFRange? {
        guard let value, let caret = range, caret.length == 0, !text.isEmpty else { return nil }
        let query = value as NSString
        let length = text.utf16.count
        let selectedLength = length - suffix.utf16.count
        guard suffix.isEmpty || text.hasSuffix(suffix), selectedLength > 0,
              caret.location >= length, caret.location <= query.length else { return nil }
        let start = caret.location - length
        let tail = query.substring(with: NSRange(location: start, length: length))
        guard tail.replacingOccurrences(of:"\u{00a0}",with:" ") == text.replacingOccurrences(of:"\u{00a0}",with:" "),
              setSelection(CFRange(location: start, length: selectedLength)) else { return nil }
        guard let selection = range, selection.location == start, selection.length == selectedLength else {
            _ = setSelection(caret)
            return nil
        }
        return caret
    }
    var editable: Bool {
        let role = attribute(kAXRoleAttribute) as? String
        return role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
    }
    func stillFocused() -> Bool {
        guard let f = Self.current(preferSpotlight:Self.spotlightAppIDs.contains(appID)), pid == f.pid, !f.secure else { return false }
        if spotlightSearch, !f.spotlightSearch { return false }
        if let window, let other = f.window, !CFEqual(window, other) { return false }
        // A renderer may replace its AX object during an edit. For exposed text fields,
        // keep the stronger identity check; opaque editors rely on the physical session,
        // which is invalidated by clicks, navigation and app activation.
        if let element, let other = f.element, editable, f.editable, !CFEqual(element, other) { return false }
        return true
    }
    var terminal: Bool { ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty"].contains(appID) }
}

final class TextAccess {
    static let marker: Int64 = 0x50554e544f4e
    static let fenceBase: Int64 = 0x505600000000
    // A replay tag identifies a null wake-up, not a physical input event.
    static let replayBase: Int64 = 0x505700000000
    static let replayRange = replayBase..<(replayBase + (1 << 33))
    private let source = CGEventSource(stateID: .privateState)
    private let postEvent: (CGEvent) -> Void
    private var restoring: (() -> Void)?
    private var clipboardGeneration: UInt64 = 0
    init(postEvent: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        self.postEvent = postEvent
    }
    static func controlEvent(_ tag: Int64) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        event.type = .null
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        return event
    }

    @discardableResult
    func postControl(_ tag: Int64) -> Bool {
        guard let event = Self.controlEvent(tag) else { return false }
        postEvent(event)
        return true
    }
    @discardableResult
    func forward(_ original: CGEvent) -> Bool {
        guard let event = forwardedEvent(original) else { return false }
        postEvent(event)
        return true
    }
    func forwardedEvent(_ original: CGEvent) -> CGEvent? {
        // A copied tap event retains WindowServer routing history and may bypass this
        // tap when posted again. Recreate it so replay follows the same ordered path.
        let event: CGEvent?
        let type = original.type
        if type == .keyDown || type == .keyUp || type == .flagsChanged {
            event = CGEvent(keyboardEventSource:source,virtualKey:UInt16(original.getIntegerValueField(.keyboardEventKeycode)),keyDown:type != .keyUp)
            event?.type = type
            event?.setIntegerValueField(.keyboardEventAutorepeat,value:original.getIntegerValueField(.keyboardEventAutorepeat))
        } else if type == .scrollWheel {
            event = CGEvent(scrollWheelEvent2Source:source,units:.pixel,wheelCount:3,
                            wheel1:Int32(clamping:original.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)),
                            wheel2:Int32(clamping:original.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)),
                            wheel3:Int32(clamping:original.getIntegerValueField(.scrollWheelEventPointDeltaAxis3)))
            for field: CGEventField in [.scrollWheelEventDeltaAxis1,.scrollWheelEventDeltaAxis2,.scrollWheelEventDeltaAxis3,.scrollWheelEventFixedPtDeltaAxis1,.scrollWheelEventFixedPtDeltaAxis2,.scrollWheelEventFixedPtDeltaAxis3,.scrollWheelEventIsContinuous,.scrollWheelEventScrollPhase,.scrollWheelEventMomentumPhase] {
                event?.setIntegerValueField(field,value:original.getIntegerValueField(field))
            }
        } else {
            event = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:original.location,mouseButton:CGMouseButton(rawValue:UInt32(original.getIntegerValueField(.mouseEventButtonNumber))) ?? .left)
            for field: CGEventField in [.mouseEventClickState,.mouseEventDeltaX,.mouseEventDeltaY] {
                event?.setIntegerValueField(field,value:original.getIntegerValueField(field))
            }
        }
        guard let event else { return nil }
        event.flags = original.flags
        event.location = original.location
        if type == .keyDown || type == .keyUp {
            let flags = event.flags
            if !flags.contains(.maskCommand) && !flags.contains(.maskControl) {
                let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let units = Array(Layouts.text(key,flags:flags).utf16)
                event.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)
            }
        }
        event.setIntegerValueField(.eventSourceUserData,value:Self.marker)
        return event
    }
    func key(_ code: UInt16, flags: CGEventFlags = []) {
        for down in [true,false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags; e?.setIntegerValueField(.eventSourceUserData, value: Self.marker); e?.post(tap: .cgSessionEventTap)
        }
    }
    /// Replay individual physical keys in the selected layout. Chromium, WebKit and
    /// terminal applications do not consistently accept multi-character key events.
    func replay(_ text: String, layout: String) {
        for stroke in Layouts.strokes(text, sourceID: layout) {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.key, keyDown: down)
                event?.flags = stroke.flags
                let units = Array(stroke.text.utf16)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                event?.post(tap: .cgSessionEventTap)
            }
        }
    }
    func erase(_ count: Int) { for _ in 0..<count { key(51) } }
    func paste(_ text: String, into focus: Focus, completion: @escaping (Bool) -> Void) {
        guard !IsSecureEventInputEnabled(), focus.stillFocused(), !focus.secure else { completion(false); return }
        finish()
        let operation = clipboardGeneration
        let board = NSPasteboard.general
        let backup = board.pasteboardItems?.map { item in item.types.compactMap { t -> (NSPasteboard.PasteboardType,Data)? in item.data(forType: t).map { (t,$0) } } } ?? []
        board.clearContents(); board.setString(text, forType: .string)
        let owned = board.changeCount
        let restore: () -> Void = {
            guard board.changeCount == owned else { return }
            board.clearContents()
            let items = backup.map { values -> NSPasteboardItem in let i = NSPasteboardItem(); for (t,d) in values { i.setData(d,forType:t) }; return i }
            if !items.isEmpty { board.writeObjects(items) }
        }
        restoring = restore
        key(9,flags: .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now()+0.3) { [weak self] in
            guard let self, self.clipboardGeneration == operation else { completion(false); return }
            self.finish()
            completion(!IsSecureEventInputEnabled())
        }
    }
    /// The original uses Command-C, including in editors without AXSelectedText.
    /// Never interpret the old pasteboard as proof that a selection was copied.
    func copySelection(from focus: Focus, completion: @escaping (String?) -> Void) {
        guard !IsSecureEventInputEnabled(), focus.stillFocused(), !focus.secure else { completion(nil); return }
        finish()
        let operation = clipboardGeneration
        let board = NSPasteboard.general
        let backup = board.pasteboardItems?.map { item in item.types.compactMap { t -> (NSPasteboard.PasteboardType,Data)? in item.data(forType:t).map { (t,$0) } } } ?? []
        board.clearContents()
        let emptyCount = board.changeCount
        var ownedCount = emptyCount
        let restore: () -> Void = {
            guard board.changeCount == ownedCount else { return }
            board.clearContents()
            let items = backup.map { values -> NSPasteboardItem in
                let item = NSPasteboardItem(); for (type,data) in values { item.setData(data,forType:type) }; return item
            }
            if !items.isEmpty { board.writeObjects(items) }
        }
        restoring = restore
        key(8, flags: .maskCommand)
        let deadline = DispatchTime.now() + .milliseconds(300)
        func poll() {
            guard self.clipboardGeneration == operation else { completion(nil); return }
            guard !IsSecureEventInputEnabled(), focus.stillFocused() else { self.finish(); completion(nil); return }
            if board.changeCount != emptyCount {
                ownedCount = board.changeCount
                let copied = board.string(forType:.string)
                self.finish()
                completion(copied?.isEmpty == false ? copied : nil)
            } else if DispatchTime.now() < deadline {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.015, execute:poll)
            } else { self.finish(); completion(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.005, execute:poll)
    }
    func finish() {
        clipboardGeneration &+= 1
        restoring?()
        restoring = nil
    }
}
