import AppKit
import Carbon
#if CHECK_TYPING
import PuntoCore
#endif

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
    static let doubleShift = ["doubleShiftWord", "doubleShiftSelection"].contains(scenario)
    static let typing = doubleShift || ["early","burst","boundary","fallback","reset"].contains(scenario)
    static let original = ["early","burst","fallback","reset"].contains(scenario) ? "☕️ gh" : "☕️ ghbdtn"
    static let externalProbe = CommandLine.arguments.contains("--probe-external")
    static let expectedPID: pid_t = externalProbe ? (pid_t(CommandLine.arguments.last ?? "") ?? 0) : getppid()
    static let externalParent = CommandLine.arguments.contains("--external-parent")
    static let fixtureRoot = ProcessInfo.processInfo.environment["PUNTO_FIXTURE_DIR"].map { URL(fileURLWithPath:$0) }
    static let corrected = ["early","reset"].contains(scenario) ? "☕️ при" : "☕️ привет" + (scenario == "boundary" ? " " : "")

    // Only touch the fixture in our parent process. Never post global keys.
    static func probe() -> Bool {
        guard expectedPID > 0, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == expectedPID,
              !externalProbe || app.bundleIdentifier == "dev.rshagiev.PuntoGestureFixture" else { print("Fixture not frontmost"); return false }
        _ = Focus.current()
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID,
              let focus = Focus.current(), focus.pid == expectedPID, !focus.secure,
              !IsSecureEventInputEnabled(), focus.value == original else { print("Fixture focus/AX unavailable; AX trusted:", AXIsProcessTrusted()); return false }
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
        if CommandLine.arguments.last == "--probe" || externalProbe { exit(probe() ? 0 : 1) }
        let previous = NSWorkspace.shared.frontmostApplication
        app.setActivationPolicy(doubleShift ? .regular : .accessory)
        if doubleShift {
            // Mirror a normal AppKit editor: Command-V and Command-C route
            // through the responder chain, not a bespoke test shortcut.
            let main = NSMenu()
            let edit = NSMenuItem(title:"Edit",action:nil,keyEquivalent:"")
            let submenu = NSMenu(title:"Edit")
            submenu.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
            submenu.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
            edit.submenu = submenu; main.addItem(edit); app.mainMenu = main
        }
        let window = NSWindow(contentRect:NSRect(x:40,y:80,width:290,height:100),
                              styleMask:[.titled], backing:.buffered, defer:false)
        window.title = "Punto · " + scenario
        let view = Editor(frame:window.contentView!.bounds)
        view.allowsUndo = true
        view.string = original
        view.setSelectedRange(scenario == "doubleShiftSelection" ? NSRange(location:original.utf16.count-6,length:6) : NSRange(location:original.utf16.count,length:0))
        window.contentView = view
        DispatchQueue.main.async {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            if scenario == "doubleShiftSelection" {
                view.setSelectedRange(NSRange(location:original.utf16.count-6,length:6))
            }
            app.activate(ignoringOtherApps:true)
        }
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [scenario,"--probe"]
        func finish(_ probeStatus: Int32) {
            let changed = !["ignored","stale"].contains(scenario)
            let expected = changed ? corrected : original
            let undo = view.undoManager!
            var ok = probeStatus == 0 && view.string == expected &&
                view.selectedRange() == NSRange(location:expected.utf16.count,length:0) &&
                undo.canUndo == changed
            if changed && undo.canUndo {
                undo.undo()
                ok = ok && view.string == original && !undo.canUndo && undo.canRedo
                undo.redo()
                ok = ok && view.string == corrected
            }
            if app.isActive { previous?.activate(options:[]) }
            window.orderOut(nil)
            print(ok ? "PASS" : "FAIL", scenario, "probe", probeStatus, "expected text", view.string == expected)
            exit(ok ? 0 : 1)
        }
        child.terminationHandler = { process in
            DispatchQueue.main.asyncAfter(deadline:.now()+0.1) { finish(process.terminationStatus) }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) {
            if doubleShift && NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() {
                print("Fixture activation unavailable"); exit(1)
            }
            if externalParent, let root = fixtureRoot {
                let ready = root.appendingPathComponent("ready-" + scenario)
                let result = root.appendingPathComponent("result-" + scenario)
                try! String(getpid()).write(to: ready, atomically: true, encoding: .utf8)
                Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
                    if let status = try? String(contentsOf:result, encoding:.utf8), let code = Int32(status) {
                        timer.invalidate(); DispatchQueue.main.async { finish(code) }
                    }
                }
            } else { try! child.run() }
        }
        if doubleShift {
            DispatchQueue.main.asyncAfter(deadline:.now()+12) {
                if child.isRunning { child.terminate() }
                print("Fixture timed out"); exit(1)
            }
        }
        app.run()
    }
}

#if CHECK_TYPING
extension EditorReplacement {
    static func checkTyping(_ focus: Focus) -> Bool {
        let pid = expectedPID
        func active() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
        }
        let root = ProcessInfo.processInfo.environment["PUNTO_FIXTURE_DIR"].map { URL(fileURLWithPath:$0) } ?? Bundle.main.executableURL!.deletingLastPathComponent()
        let folder = root.appendingPathComponent(scenario)
        let settings = Settings(folder:folder)
        settings.value = Preferences()
        settings.refreshLayouts()
        settings.value.automatic = !doubleShift
        let tapKey: UInt16 = scenario == "doubleShiftSelection" ? 60 : 56
        if doubleShift { settings.value.shortcuts[1] = Shortcut(key:tapKey,modifiers:Shortcut.shift,taps:2); settings.setAppMode(.manual, for: focus.appID) }
        settings.value.sound = false
        settings.value.showConversionFeedback = false
        let previous = Layouts.currentID
        guard active(), settings.value.canConvertLayout, Layouts.select(settings.value.english) else { print("Fixture input source unavailable"); return false }
        defer { if active() { _ = Layouts.select(previous) } }

        var posted = 0
        let access = TextAccess { event in
            guard active() else { return }
            posted += 1
            event.postToPid(pid)
        }
        let resources = ProcessInfo.processInfo.environment["PUNTO_FIXTURE_RESOURCES"] ?? "Resources"
        let engine = KeyboardEngine(settings:settings, resources:URL(fileURLWithPath:resources), access:access)
        let mask = [CGEventType.keyDown,.keyUp,.flagsChanged,.null].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreateForPid(pid:pid, place:.headInsertEventTap, options:.defaultTap,
            eventsOfInterest:mask, callback:{ _,type,event,context in
                let engine = Unmanaged<KeyboardEngine>.fromOpaque(context!).takeUnretainedValue()
                let result = engine.handle(type,event)
                if EditorReplacement.scenario == "reset", type == .keyDown { engine.reset() }
                guard let result else { return nil }
                return result === event ? Unmanaged.passUnretained(result) : Unmanaged.passRetained(result)
            }, userInfo:Unmanaged.passUnretained(engine).toOpaque()) else { print("Fixture PID tap unavailable"); return false }
        defer { CFMachPortInvalidate(tap) }
        let source = CFMachPortCreateRunLoopSource(nil,tap,0)!
        CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
        CGEvent.tapEnable(tap:tap,enable:true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        guard active(), focus.stillFocused(), focus.value == original else { print("Fixture focus changed"); return false }
        engine.owner = focus
        engine.ownerSource = settings.value.english
        engine.ownerPID = pid
        engine.buffer.append(String(original.dropFirst(2)))
        if doubleShift {
            if scenario == "doubleShiftSelection" {
                engine.buffer.reset()
                guard focus.selected == "ghbdtn" else { print("Fixture selection not established"); return false }
            }
            // Exercise the real PID event tap, without posting any global keys.
            for _ in 0..<2 {
                for down in [true,false] {
                    guard active(), focus.stillFocused(), let event = CGEvent(keyboardEventSource:nil,virtualKey:tapKey,keyDown:down) else { return false }
                    event.type = .flagsChanged
                    event.flags = down ? CGEventFlags(rawValue: Shortcut.shift | (tapKey == 56 ? 2 : 4)) : []
                    event.postToPid(pid)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            print("Double Shift fixture outcome", "corrected", focus.value == corrected, "busy", engine.busy, "tap disables", engine.tapDisableCount, "posted", posted)
            return active() && focus.value == corrected && !engine.busy && engine.tapDisableCount == 0
        }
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
