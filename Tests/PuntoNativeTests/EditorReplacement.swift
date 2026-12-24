import AppKit
import Carbon

private final class Editor: NSTextView {
    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        super.setAccessibilitySelectedTextRange(range)
        if EditorReplacement.scenario == "slowSelection", range.length > 0 {
            Thread.sleep(forTimeInterval:0.035)
        }
    }

    override func setAccessibilitySelectedText(_ text: String?) {
        if ["ignored","fallback"].contains(EditorReplacement.scenario) { return }
        super.setAccessibilitySelectedText(text)
        if EditorReplacement.scenario == "delayed" {
            // The edit has committed, but the client will time out waiting for its reply.
            Thread.sleep(forTimeInterval: 0.035)
        }
    }
}

@main
private enum EditorReplacement {
    static let scenario = CommandLine.arguments[1]
    static let typing = ["early","burst","boundary","fallback","reset"].contains(scenario)
    static let original = ["early","burst","fallback","reset"].contains(scenario) ? "☕️ gh" : "☕️ ghbdtn"
    static let corrected = ["early","reset"].contains(scenario) ? "☕️ при" : "☕️ привет" + (scenario == "boundary" ? " " : "")

    // Only touch the fixture in our parent process. Never post global keys.
    static func probe() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getppid() else { return false }
        _ = Focus.current()
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getppid(),
              let focus = Focus.current(), focus.pid == getppid(), !focus.secure,
              !IsSecureEventInputEnabled(), focus.value == original else { return false }
        #if CHECK_TYPING
        if typing { return checkTyping(focus) }
        #endif
        let result = focus.replaceTail(scenario == "stale" ? "abcdef" : "ghbdtn", with:"привет")
        print("AX result",result)
        switch scenario {
        case "stale": return result == .stale
        case "ignored": return result == .replay
        default: return result == .applied
        }
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.last == "--probe" { exit(probe() ? 0 : 1) }
        let previous = NSWorkspace.shared.frontmostApplication
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect:NSRect(x:40,y:80,width:290,height:100),
                              styleMask:[.titled], backing:.buffered, defer:false)
        window.title = "Punto · " + scenario
        let view = Editor(frame:window.contentView!.bounds)
        view.allowsUndo = true
        view.string = original
        view.setSelectedRange(NSRange(location:original.utf16.count,length:0))
        window.contentView = view
        DispatchQueue.main.async {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            app.activate(ignoringOtherApps:true)
        }
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [scenario,"--probe"]
        child.terminationHandler = { process in
            DispatchQueue.main.asyncAfter(deadline:.now()+0.1) {
                let changed = !["ignored","stale"].contains(scenario)
                let expected = changed ? corrected : original
                let undo = view.undoManager!
                var ok = process.terminationStatus == 0 && view.string == expected &&
                    view.selectedRange() == NSRange(location:expected.utf16.count,length:0) &&
                    undo.canUndo == changed
                if changed {
                    undo.undo()
                    ok = ok && view.string == original && !undo.canUndo && undo.canRedo
                    undo.redo()
                    ok = ok && view.string == corrected
                }
                if app.isActive { previous?.activate(options:[]) }
                window.orderOut(nil)
                print(ok ? "PASS" : "FAIL", scenario)
                exit(ok ? 0 : 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { try! child.run() }
        app.run()
    }
}

#if CHECK_TYPING
extension EditorReplacement {
    static func checkTyping(_ focus: Focus) -> Bool {
        let pid = getppid()
        func active() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
        }
        let folder = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent(scenario)
        let settings = Settings(folder:folder)
        settings.value = Preferences()
        settings.refreshLayouts()
        settings.value.automatic = true
        settings.value.sound = false
        settings.value.showConversionFeedback = false
        let previous = Layouts.currentID
        guard active(), settings.value.canConvertLayout, Layouts.select(settings.value.english) else { return false }
        defer { if active() { _ = Layouts.select(previous) } }

        var posted = 0
        let access = TextAccess { event in
            guard active() else { return }
            posted += 1
            event.postToPid(pid)
        }
        let engine = KeyboardEngine(settings:settings, resources:URL(fileURLWithPath:"Resources"), access:access)
        let mask = [CGEventType.keyDown,.keyUp,.null].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreateForPid(pid:pid, place:.headInsertEventTap, options:.defaultTap,
            eventsOfInterest:mask, callback:{ _,type,event,context in
                let engine = Unmanaged<KeyboardEngine>.fromOpaque(context!).takeUnretainedValue()
                let result = engine.handle(type,event)
                if EditorReplacement.scenario == "reset", type == .keyDown { engine.reset() }
                guard let result else { return nil }
                return result === event ? Unmanaged.passUnretained(result) : Unmanaged.passRetained(result)
            }, userInfo:Unmanaged.passUnretained(engine).toOpaque()) else { return false }
        defer { CFMachPortInvalidate(tap) }
        let source = CFMachPortCreateRunLoopSource(nil,tap,0)!
        CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
        CGEvent.tapEnable(tap:tap,enable:true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        guard active(), focus.stillFocused(), focus.value == original else { return false }
        engine.owner = focus
        engine.ownerSource = settings.value.english
        engine.ownerPID = pid
        engine.buffer.append(String(original.dropFirst(2)))
        // Queue the old layout's Unicode deliberately, including key releases.
        let keys: [(UInt16,String)] = scenario == "boundary" ? [(49," ")] :
            (["early","reset"].contains(scenario) ? [(11,"b")] : [(11,"b"),(2,"d"),(17,"t"),(45,"n")])
        for (code,letter) in keys {
            for down in [true,false] {
                guard let event = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down) else { return false }
                event.flags = []
                let units = Array(letter.utf16)
                event.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)
                event.postToPid(pid)
            }
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.6))
        print(scenario,"posted",posted,"max callback ms",engine.maxCallbackSeconds * 1000)
        let target = scenario == "reset" ? settings.value.english : settings.value.russian
        let expectedUndo: String? = scenario == "reset" ? nil : (scenario == "early" ? "ghb" : "ghbdtn")
        return active() && Layouts.currentID == target &&
            !engine.busy && engine.deferredEvents.isEmpty && engine.suppressedKeys.isEmpty &&
            engine.tapDisableCount == 0 && engine.undo?.before == expectedUndo &&
            (scenario == "fallback" ? posted > 0 && engine.lastFence != 0 : posted == 0)
    }
}
#endif
