import AppKit
import ApplicationServices
import Carbon

/// Opt-in integration test. Only activates its own empty temporary editor.
@main
private enum ConversionFeedbackChecks {
    static func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func probe() -> Bool {
        let pid = getppid()
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var raw: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &raw)
        // Warm the editor's AX tree before invoking the production 5ms path.
        wait(0.15)
        guard let focus = Focus.current(), focus.pid == pid, focus.editable else { return false }
        let feedback = ConversionFeedback()
        defer { feedback.hide() }
        func visible() -> Bool { feedback.diagnostics["visible"] as? Bool == true }
        feedback.show("A", pid: pid)
        guard visible(), feedback.count == 1, feedback.presentationCount == 1 else { return false }
        wait(0.30)
        feedback.show("РУ", pid: pid)
        guard visible(), feedback.count == 2, feedback.presentationCount == 1,
              feedback.diagnostics["label"] as? String == "РУ" else { return false }
        // The first timer would have expired. Its cancellation must keep the new label visible.
        wait(0.28)
        guard visible() else { return false }
        wait(0.30)
        guard !visible() else { return false }
        feedback.show("A", pid: pid)
        guard visible(), feedback.presentationCount == 2 else { return false }
        feedback.hide()
        return !visible()
    }

    @MainActor static func main() {
        if CommandLine.arguments.last == "--probe" { exit(probe() ? 0 : 1) }
        let app = NSApplication.shared
        let previous = NSWorkspace.shared.frontmostApplication
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x:40,y:80,width:290,height:100),
                              styleMask:[.titled], backing:.buffered, defer:false)
        window.title = "Punto feedback regression fixture"
        let view = NSTextView(frame:window.contentView!.bounds)
        view.string = "test"
        view.setSelectedRange(NSRange(location:4,length:0))
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps:true)
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--probe"]
        child.terminationHandler = { process in
            DispatchQueue.main.async {
                if app.isActive { previous?.activate(options:[]) }
                window.orderOut(nil)
                let ok = process.terminationStatus == 0
                print(ok ? "PASS feedback reuses visible panel and restarts dismissal timer" : "FAIL feedback")
                exit(ok ? 0 : 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7) {
            window.makeFirstResponder(view)
            do { try child.run() } catch { print(error); exit(1) }
        }
        app.run()
    }
}
