import AppKit
import Carbon

private final class Editor: NSTextView {
    override func setAccessibilitySelectedText(_ text: String?) {
        if EditorReplacement.scenario == "ignored" { return }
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
    static let original = "☕️ ghbdtn"
    static let corrected = "☕️ привет"

    // Only touch the fixture in our parent process. No global keys or layout changes.
    static func probe() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getppid() else { return false }
        _ = Focus.current()
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getppid(),
              let focus = Focus.current(), focus.pid == getppid(), !focus.secure,
              !IsSecureEventInputEnabled(), focus.value == original else { return false }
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
                let changed = scenario == "normal" || scenario == "delayed"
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
