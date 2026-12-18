import Foundation

@main
enum KeyboardSetupChecks {
    static func main() {
        verify(granted: [], canTap: false, missing: .accessibility, probes: 0)
        verify(granted: [.inputMonitoring], canTap: true, missing: .accessibility, probes: 0)
        verify(granted: [.accessibility], canTap: false, missing: .postEvents, probes: 0)
        verify(granted: [.accessibility, .postEvents], canTap: true, missing: nil, probes: 1)
        verify(granted: [.accessibility, .postEvents], canTap: false, missing: .inputMonitoring, probes: 1)
        verify(granted: [.accessibility, .postEvents, .inputMonitoring], canTap: false, missing: nil, probes: 0)
        for (major, minor, expected) in [(14, 0, false), (26, 6, false), (27, 2, false), (27, 3, true), (27, 4, true), (28, 0, true)] {
            let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            precondition(KeyboardPermission.usesAppPicker(on: version) == expected)
        }
        let size = CGSize(width: 300, height: 440)
        for offset in [-1440, 0, 1440] {
            let screen = CGRect(x: offset, y: -300, width: 1440, height: 900)
            for x in [0, 270, 540] {
                let window = CGRect(x: offset + x, y: 0, width: 900, height: 600)
                let frame = PermissionGuideLayout.frame(beside: window, in: screen, size: size)
                if x == 0 || x == 540 {
                    precondition(frame != nil && screen.contains(frame!) && !window.intersects(frame!))
                } else {
                    precondition(frame == nil)
                }
            }
            precondition(PermissionGuideLayout.frame(beside: screen, in: screen, size: size) == nil)
        }
        // Approximate point sizes of Settings and its sheets in the Golden Gate recordings.
        let pane = CGRect(x: 70, y: 218, width: 740, height: 625)
        let menu = CGRect(x: 319, y: 472, width: 180, height: 95)
        let scope = CGRect(x: 170, y: 315, width: 540, height: 260)
        let warnings = CGRect(x: 170, y: 280, width: 540, height: 790)
        let auth = CGRect(x: 315, y: 390, width: 250, height: 310)
        let guide = GuideProgress()
        let sequence: [([CGRect], OverrideStep)] = [
            ([], .add), ([menu], .select), ([scope], .scope), ([warnings], .warnings),
            ([auth, warnings], .authenticate), ([], .add), ([menu.offsetBy(dx: 800, dy: 0)], .add)
        ]
        for (windows, expected) in sequence {
            guide.observe(.suggested(in: pane, windows: windows, previous: guide.step))
            precondition(guide.step == expected)
        }
        guide.step = .scope
        guide.observe(.add)
        precondition(guide.step == .scope)
        guide.reset()
        precondition(guide.step == .add && !guide.retried)
        print("PASS: guide highlights, cancellation, unrelated window and manual selection")
        var granted = false
        var opened: [URL] = []
        var axRequests = 0, requests = 0, grants = 0, cancellations = 0
        let setup = PermissionSetup(check: { _ in granted }, open: { opened.append($0); return true },
                                    requestAccessibility: { axRequests += 1 },
                                    requestPost: { requests += 1; return false }, onDismiss: { cancellations += 1 })
        func start(_ permission: KeyboardPermission, resume: Bool = false, retry: Bool = false) {
            precondition(setup.show(permission, resume: resume, retry: retry) { grants += 1 })
        }
        start(.accessibility)
        precondition(axRequests == 0 && !setup.progress.retried)
        setup.progress.retry()
        precondition(axRequests == 1 && setup.progress.retried)
        granted = true
        setup.progress.retry()
        granted = false
        setup.dismiss()
        setup.progress.retry()
        precondition(axRequests == 1)
        print("PASS: explicit AX retry only while pending, no prompt after grant or dismissal")
        precondition(cancellations == 1 && opened == [KeyboardPermission.accessibility.settingsURL])
        start(.postEvents)
        precondition(!setup.progress.retried && requests == 1)
        setup.progress.retry()
        precondition(requests == 2 && axRequests == 1)
        start(.postEvents, retry: true)
        start(.inputMonitoring)
        start(.inputMonitoring, resume: true)
        precondition(requests == 2 && opened.count == 3 && opened.last == KeyboardPermission.inputMonitoring.settingsURL)
        RunLoop.main.run(until: Date().addingTimeInterval(0.75))
        precondition(grants == 0 && requests == 2 && opened.count == 3)
        granted = true
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))
        precondition(grants == 1 && requests == 2 && opened.count == 3)
        let failure = PermissionSetup(check: { _ in false }, open: { _ in false }, onDismiss: {})
        precondition(!failure.show(.accessibility, resume: false, retry: false) { fatalError() })
        print("PASS: cancel, retry, passive resume, delayed grant, failed pane open")
        print("PASS: macOS picker boundary, adjacent guide and no-room fallback")
        print("PASS: requests only the next missing keyboard capability")
    }

    private static func verify(granted: [KeyboardPermission], canTap: Bool,
                               missing: KeyboardPermission?, probes expectedProbes: Int) {
        var probes = 0
        let actual = KeyboardPermission.firstMissing(check: { granted.contains($0) }, canTapKeys: {
            probes += 1
            return canTap
        })
        precondition(actual == missing && probes == expectedProbes,
                     "Unexpected permission step for \(granted), canTap=\(canTap): \(String(describing: actual))")
    }
}
