import AppKit
import ApplicationServices
import SwiftUI

extension KeyboardPermission {
    var settingsURL: URL {
        let pane = self == .inputMonitoring ? "Privacy_ListenEvent" : "Privacy_Accessibility"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }
}

final class PermissionSetup {
    let progress = GuideProgress()
    private var panel: NSPanel?
    private var timer: Timer?
    private var windowID: CGWindowID?
    private let onDismiss: () -> Void
    private var dismissedGuide = false
    private let check: (KeyboardPermission) -> Bool
    private let open: (URL) -> Bool
    private let requestAccessibility: () -> Void
    private let requestPost: () -> Bool

    init(check: @escaping (KeyboardPermission) -> Bool = { $0.isGranted },
         open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
         requestAccessibility: @escaping () -> Void = {
             let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
             _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
         },
         requestPost: @escaping () -> Bool = CGRequestPostEventAccess,
         onDismiss: @escaping () -> Void) {
        self.check = check
        self.open = open
        self.requestAccessibility = requestAccessibility
        self.requestPost = requestPost
        self.onDismiss = onDismiss
    }

    // Only explicit setup can open a pane or prompt. A relaunch resumes observation.
    func show(_ permission: KeyboardPermission, resume: Bool, retry: Bool,
              onGrant: @escaping () -> Void) -> Bool {
        close()
        progress.reset()
        dismissedGuide = resume
        if !resume && !check(permission) {
            if permission == .postEvents && !retry {
                _ = requestPost()
                dismissedGuide = true
            } else {
                guard open(permission.settingsURL) else { return false }
            }
        }
        progress.requestAgain = { [weak self] in
            guard let self, !self.check(permission) else { return }
            switch permission {
            case .accessibility: self.requestAccessibility()
            case .postEvents: _ = self.requestPost()
            case .inputMonitoring: break // No override guide for this permission.
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 20 * 60
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            // macOS may close the pane at the same time it commits the grant.
            if self.check(permission) {
                self.close()
                onGrant()
            } else if ProcessInfo.processInfo.systemUptime >= deadline {
                self.dismiss()
            } else if !self.dismissedGuide {
                self.positionGuide(for: permission)
            }
        }
        timer.tolerance = 0.1
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    func close() {
        progress.requestAgain = nil
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        windowID = nil
        dismissedGuide = false
    }

    func dismiss() {
        close()
        onDismiss()
    }

    private func positionGuide(for permission: KeyboardPermission) {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == "com.apple.systempreferences",
              let (id, bounds, otherWindows) = settingsWindow(pid: front.processIdentifier) else {
            panel?.orderOut(nil)
            if let windowID,
               let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID),
               CFArrayGetCount(windows) == 0 {
                dismissedGuide = true
            }
            return
        }
        if permission.usesOverride {
            progress.observe(.suggested(in: bounds, windows: otherWindows, previous: progress.step))
        }
        let window = CGRect(x: bounds.minX, y: CGDisplayBounds(CGMainDisplayID()).maxY - bounds.maxY,
                            width: bounds.width, height: bounds.height)
        let guide = panel ?? makePanel(permission)
        panel = guide
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: window.midX, y: window.midY)) }),
              let frame = PermissionGuideLayout.frame(beside: window, in: screen.visibleFrame, size: guide.frame.size)
        else {
            guide.orderOut(nil)
            return
        }
        if guide.frame != frame { guide.setFrame(frame, display: false) }
        // Keep sheets, menus and the moving settings window above the guide.
        if !guide.isVisible || windowID != id { guide.order(.below, relativeTo: Int(id)) }
        windowID = id
    }

    private func settingsWindow(pid: pid_t) -> (CGWindowID, CGRect, [CGRect])? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        var candidates: [(CGWindowID, CGRect)] = []
        var panes: [(CGWindowID, CGRect)] = []
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? Int == Int(pid),
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let values = window[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: values as CFDictionary) else { continue }
            candidates.append((id, bounds))
            if window[kCGWindowLayer as String] as? Int == 0, bounds.width >= 500, bounds.height >= 350 {
                panes.append((id, bounds))
            }
        }
        guard let main = panes.first(where: { $0.0 == windowID }) ?? panes.max(by: { $0.1.width < $1.1.width }) else { return nil }
        return (main.0, main.1, candidates.filter { $0.0 != main.0 }.map { $0.1 })
    }

    private func makePanel(_ permission: KeyboardPermission) -> NSPanel {
        let content = NSHostingView(rootView: PermissionGuide(permission: permission, progress: progress) { [weak self] in
            self?.dismissedGuide = true
            self?.panel?.orderOut(nil)
        })
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.animationBehavior = .none
        panel.contentView = content
        return panel
    }
}

// Geometry suggests which instruction to emphasize. It never authorizes a transition
// in the keyboard engine. No window titles, screenshots or input events are needed.
enum OverrideStep: Int, CaseIterable {
    case add = 1, select, scope, warnings, authenticate

    static func suggested(in pane: CGRect, windows: [CGRect], previous: Self) -> Self {
        let centered = windows.filter {
            abs($0.midX - pane.midX) < 40 && $0.intersects(pane)
        }
        let warning = centered.contains { (450...650).contains($0.width) && $0.height >= 540 }
        if warning || previous == .warnings || previous == .authenticate {
            if centered.contains(where: { (210...390).contains($0.width) && (180...440).contains($0.height) }) {
                return .authenticate
            }
        }
        if warning { return .warnings }
        if centered.contains(where: { (450...650).contains($0.width) && (180...390).contains($0.height) }) {
            return .scope
        }
        if windows.contains(where: { (110...380).contains($0.width) && (48...500).contains($0.height)
            && (150...300).contains($0.minX - pane.minX) && $0.intersects(pane) }) {
            return .select
        }
        return .add
    }
}

final class GuideProgress: ObservableObject {
    @Published var step = OverrideStep.add
    private var observation = OverrideStep.add

    fileprivate var requestAgain: (() -> Void)?
    @Published private(set) var retried = false

    func reset() {
        step = .add
        observation = .add
        retried = false
    }

    func retry() {
        guard let requestAgain else { return }
        retried = true
        requestAgain()
    }

    func observe(_ next: OverrideStep) {
        guard next != observation else { return }
        observation = next
        step = next
    }
}

struct OverrideSteps: View {
    @ObservedObject var progress: GuideProgress

    private func instruction(_ step: OverrideStep) -> LocalizedStringKey {
        switch step {
        case .add: return "Нажмите **«+»** под списком приложений."
        case .select: return "В **Recently Requested** выберите **PuntoNative**."
        case .scope: return "**Choose Apps** ограничит доступ. Для полного доступа к Mac выберите **Override System Protections**."
        case .warnings: return "Прочитайте предупреждения. Если согласны, нажмите **OK** в каждом, затем **Allow System & App Protection Override**."
        case .authenticate: return "Подтвердите через **Touch ID** или **Use Password…** → **Modify Settings**."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(OverrideStep.allCases, id: \.self) { step in
                let current = progress.step == step
                Button {
                    progress.step = step
                } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Text(String(step.rawValue)).font(.caption.bold())
                            .frame(width: 21, height: 21)
                            .foregroundStyle(current ? Color.white : Color.primary)
                            .background(current ? Color.accentColor : Color.secondary.opacity(0.18), in: Circle())
                        Text(instruction(step)).font(.callout).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(7)
                    .background(current ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
            Divider().padding(.vertical, 5)
            HStack {
                Text("Нет в списке?").font(.callout.bold())
                Spacer()
                Button("Запросить снова") { progress.retry() }
                    .controlSize(.small)
            }
            if progress.retried {
                Text("Если запроса нет, нажмите «+» → Choose App… и выберите \(Bundle.main.bundleURL.lastPathComponent).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PermissionGuide: View {
    let permission: KeyboardPermission
    let progress: GuideProgress
    let close: () -> Void
    private let bundle = Bundle.main.bundleURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: bundle.path)).resizable().frame(width: 24, height: 24)
                Text("Punto Native").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Скрыть подсказку")
            }
            if permission.usesOverride {
                OverrideSteps(progress: progress)
            } else {
                Text("Включите Punto Native в разделе «\(permission.paneName)».")
                if KeyboardPermission.usesAppPicker(on: ProcessInfo.processInfo.operatingSystemVersion) {
                    Text("Если приложения нет в списке, нажмите «+» и выберите \(bundle.lastPathComponent).")
                } else {
                    Text("Если приложения нет в списке, перетащите его туда.")
                    Text(bundle.lastPathComponent).fontWeight(.medium)
                        .frame(maxWidth: .infinity).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        .overlay { PermissionDragTile(bundle: bundle, name: bundle.lastPathComponent,
                                                     icon: NSWorkspace.shared.icon(forFile: bundle.path)) }
                }
            }
            Label("Punto сам проверит доступ", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14).frame(width: 300).fixedSize()
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }
}

// Legacy file drag adapted from T3 Code's MacPermissionHelper (MIT).
private struct PermissionDragTile: NSViewRepresentable {
    let bundle: URL
    let name: String
    let icon: NSImage

    func makeNSView(context: Context) -> PermissionDragButton { PermissionDragButton(bundle: bundle, name: name, icon: icon) }
    func updateNSView(_ view: PermissionDragButton, context: Context) {}
}

private final class PermissionDragButton: NSButton, NSDraggingSource {
    private let bundle: URL
    private let dragIcon: NSImage
    private var dragStart: NSPoint?

    init(bundle: URL, name: String, icon: NSImage) {
        self.bundle = bundle
        dragIcon = icon
        super.init(frame: .zero)
        setAccessibilityLabel(name)
        toolTip = "Перетащить в список или показать в Finder"
        setAccessibilityHelp(toolTip)
        target = self
        action = #selector(revealInFinder)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {} // SwiftUI draws the tile below this drag surface.

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
        highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }

        dragStart = nil
        highlight(false)
        let item = NSDraggingItem(pasteboardWriter: bundle as NSURL)
        let location = convert(point, from: nil)
        item.setDraggingFrame(NSRect(x: location.x - 16, y: location.y - 16, width: 32, height: 32),
                              contents: dragIcon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        highlight(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { performClick(nil) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([bundle])
    }
}
