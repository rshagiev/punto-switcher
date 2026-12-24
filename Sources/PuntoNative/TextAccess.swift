import AppKit
import ApplicationServices
import Carbon

struct TextEditReadback {
    let start: Int
    let before: String
    let after: String

    init?(value: String, start: Int, before: String, after: String) {
        self.init(start:start, before:before, after:after) { Self.slice(value, $0) }
    }

    init?(start: Int, before: String, after: String, read: (CFRange) -> String?) {
        guard start >= 0, before != after,
              Self.matches(read(CFRange(location:start, length:before.utf16.count)), before) else { return nil }
        self.start = start
        self.before = before
        self.after = after
    }

    func confirms(_ value: String) -> Bool { confirms { Self.slice(value, $0) } }

    func confirms(read: (CFRange) -> String?) -> Bool {
        guard Self.matches(read(CFRange(location:start,length:after.utf16.count)), after) else { return false }
        // Only a prefix ambiguity requires a second read.
        if after.utf16.count == before.utf16.count { return !Self.matches(after, before) }
        return !Self.matches(read(CFRange(location:start,length:before.utf16.count)), before)
    }

    static func slice(_ value: String, _ range: CFRange) -> String? {
        let text = value as NSString
        guard range.location >= 0, range.length >= 0, range.location <= text.length,
              range.length <= text.length - range.location else { return nil }
        return text.substring(with:NSRange(location:range.location,length:range.length))
    }

    static func matches(_ value: String?, _ expected: String) -> Bool {
        value?.replacingOccurrences(of:"\u{00a0}",with:" ") == expected.replacingOccurrences(of:"\u{00a0}",with:" ")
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
    func text(in span: CFRange, allowFullValue: Bool = true) -> String? {
        guard let element, span.location >= 0, span.length >= 0 else { return nil }
        var span = span
        guard let parameter = AXValueCreate(.cfRange, &span) else { return nil }
        var raw: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element,
            kAXStringForRangeParameterizedAttribute as CFString, parameter, &raw)
        if status == .success { return raw as? String }
        // Keep compatibility with editors that expose AXValue only. Never
        // amplify a timed-out request into a read of the entire document.
        guard allowFullValue, status != .cannotComplete, let value else { return nil }
        return TextEditReadback.slice(value, span)
    }

    func selectTypedTail(_ text: String, preserving suffix: String = "") -> CFRange? {
        guard let caret = range, caret.length == 0, !text.isEmpty else { return nil }
        let length = text.utf16.count
        let selectedLength = length - suffix.utf16.count
        guard suffix.isEmpty || text.hasSuffix(suffix), selectedLength > 0, caret.location >= length else { return nil }
        let start = caret.location - length
        guard TextEditReadback.matches(self.text(in:CFRange(location:start,length:length)),text),
              setSelection(CFRange(location:start,length:selectedLength)) else { return nil }
        guard let selection = range, selection.location == start, selection.length == selectedLength else {
            _ = setSelection(caret)
            return nil
        }
        return caret
    }
    enum Replacement {
        case replay, applied, stale, uncertain
    }

    private func sameField() -> Bool {
        guard !IsSecureEventInputEnabled(), let element,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.025)
        var current: CFTypeRef?
        return AXUIElementCopyAttributeValue(root,kAXFocusedUIElementAttribute as CFString,&current) == .success
            && current.map { CFEqual(element,$0) } == true && !secure
    }

    var electron: Bool {
        guard let app = NSRunningApplication(processIdentifier:pid)?.bundleURL else { return false }
        let framework = app.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath:framework.path)
    }

    // Web renderers can acknowledge an AX write without updating the page's
    // input model or undo stack. Only use native, writable plain text controls.
    private var nativeTextControl: Bool {
        guard !terminal, !spotlightSearch, let element, let window, !electron else { return false }
        // Read role and parent in the same IPC round trip at each level.
        let attributes = [kAXRoleAttribute, kAXParentAttribute] as CFArray
        var node = element
        for depth in 0..<12 {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node,attributes,[],&raw) == .success,
                  let pair = raw as? [AnyObject], pair.count == 2,
                  let role = pair[0] as? String, role != "AXWebArea",
                  CFGetTypeID(pair[1]) == AXUIElementGetTypeID() else { return false }
            if depth == 0 && role != kAXTextFieldRole && role != kAXTextAreaRole { return false }
            node = pair[1] as! AXUIElement
            if CFEqual(node,window) {
                var writable = DarwinBoolean(false)
                return AXUIElementIsAttributeSettable(element,kAXSelectedTextAttribute as CFString,&writable) == .success && writable.boolValue
            }
            AXUIElementSetMessagingTimeout(node,0.005)
        }
        return false
    }

    func replaceTail(_ before: String, with after: String) -> Replacement {
        guard !before.isEmpty, nativeTextControl, let element else { return .replay }
        // The first range read can involve laying out the native field. Keep
        // the longer timeout local to the edit, never to general key handling.
        AXUIElementSetMessagingTimeout(element,0.025)
        defer { AXUIElementSetMessagingTimeout(element,0.005) }
        guard let caret = range else { return .replay }
        guard caret.length == 0, caret.location >= before.utf16.count else { return .stale }
        let span = CFRange(location:caret.location-before.utf16.count,length:before.utf16.count)
        guard let tail = text(in:span,allowFullValue:false) else { return .replay }
        guard TextEditReadback.matches(tail,before), sameField() else { return .stale }

        func selectionIs(_ expected: CFRange) -> Bool {
            guard let actual = range else { return false }
            return actual.location == expected.location && actual.length == expected.length
        }
        func restore() -> Bool {
            guard sameField() else { return false }
            return selectionIs(caret) || (selectionIs(span) && setSelection(caret) && selectionIs(caret))
        }
        guard selectionIs(caret) else { return .stale }
        // Setting the selection can time out while AppKit redraws it. The
        // actual range and selected text decide whether the edit is safe.
        _ = setSelection(span)
        guard selectionIs(span), TextEditReadback.matches(selected,before), sameField() else {
            return restore() && TextEditReadback.matches(text(in:span,allowFullValue:false),before) ? .replay : .stale
        }
        let status = AXUIElementSetAttributeValue(element,kAXSelectedTextAttribute as CFString,after as CFString)
        // The editor can commit a write even when its reply times out. Never
        // erase again after an ambiguous result, or move another field's caret.
        guard sameField() else { return .uncertain }
        let written = CFRange(location:span.location,length:after.utf16.count)
        if TextEditReadback.matches(text(in:written,allowFullValue:false),after) {
            let end = CFRange(location:written.location+written.length,length:0)
            if selectionIs(end) { return .applied }
            guard selectionIs(written), setSelection(end), selectionIs(end) else { return .uncertain }
            return .applied
        }
        guard status != .cannotComplete,
              TextEditReadback.matches(text(in:span,allowFullValue:false),before),
              restore(), TextEditReadback.matches(text(in:span,allowFullValue:false),before),
              sameField() else { return .uncertain }
        return .replay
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
            e?.flags = flags; e?.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            if let e { postEvent(e) }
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
                if let event { postEvent(event) }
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
