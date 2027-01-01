import AppKit
import Carbon
import OSLog
import PuntoCore

enum KeyboardStartBlocker: Equatable {
    case originalPuntoRunning
    case permission(KeyboardPermission)
    case eventTapUnavailable
}

final class KeyboardEngine {
    private let log = Logger(subsystem:"dev.rshagiev.PuntoNative",category:"Keyboard")
    let settings: Settings
    let access: TextAccess
    let feedback = ConversionFeedback()
    let conversionDiagnostics = ConversionDiagnostics()
    var pendingFeedback: (pid:pid_t,source:String)?
    let rules: AutoRules
    let endings: TrailingPunctuation.Endings
    var tap: CFMachPort?
    var tapSource: CFRunLoopSource?
    var buffer = TypingBuffer()
    var chord = ChordTracker()
    private var modifierTaps = KeyTapSequence()
    private var keyTaps = KeyTapSequence()
    private var modifierFocus: (() -> Bool)?
    private var keyFocus: (() -> Bool)?
    private let captureTapFocus: () -> (() -> Bool)?
    private var captureTaps = KeyTapSequence()
    private var captureOrdinaryChord = false
    private var captureTimer: DispatchWorkItem?
    private var captureCandidate: Shortcut?
    var owner: Focus?
    var ownerPID: pid_t = 0
    var ownerSource = ""
    var undo: (before: String, after: String, suffix: String, focus: Focus, source: String, automatic: Bool, learningWord: String?)?
    var justConverted = false
    private var operationCounter: UInt64 = 0
    private var inputOperation: UInt64?
    var busy: Bool { inputOperation != nil }
    private(set) var deferredEvents: [(event: CGEvent, ignoreModifierGesture: Bool)] = []
    private let captureReplayDestination: () -> (() -> Bool)
    private var replayDestinationMatches: (() -> Bool)?
    private(set) var pendingReplay: Int64?
    private var replayCounter: UInt32 = 0
    private var replayTimeout: DispatchWorkItem?
    private let replayWait: DispatchTimeInterval
    private var waitingForModifierRelease = false
    private let currentModifierFlags: () -> CGEventFlags
    private struct PendingLayout {
        let id: String
        let source: TISInputSource
        let from: String
        let focus: Focus
        let deadline: DispatchTime
    }
    private var nextLayout: PendingLayout?
    private var directSwitchTime: CGEventTimestamp = 0
    var fenceCounter: Int64 = 0
    private enum EditPurpose {
        case automatic, manual(UserRule?), undo(learn: String?)

        var isAutomatic: Bool {
            if case .automatic = self { return true }
            return false
        }

        var diagnosticReason: String {
            switch self {
            case .automatic: return "automaticReplacementScheduled"
            case .manual: return "manualReplacementScheduled"
            case .undo: return "undoScheduled"
            }
        }
    }

    private var pendingEdit: (tag: Int64, operation: UInt64, purpose: EditPurpose, focus: Focus, readback: TextEditReadback?)?
    var pendingFence: Int64? { pendingEdit?.tag }
    private var readbackEpoch: UInt64 = 0
    private var manualRuleRevision: UInt64 = 0
    private(set) var lastManualRule: UserRule?
    var pendingLearningPrompt: String?
    var generation: UInt64 = 0
    var shortcutRecorder = ShortcutRecorder()
    var appLayouts: [String: String] = [:]
    var lastApp = ""
    var workspaceObserver: NSObjectProtocol?
    var enabledSourcesObserver: NSObjectProtocol?
    var inputSourceObserver: NSObjectProtocol?
    var lastInputSource = ""
    var silentSourceChange: String?
    var maintenance: Timer?
    var diagnosticTimer: Timer?
    var lastTag: Int64 = 0
    var lastFence: Int64 = 0
    var maxCallbackSeconds: Double = 0
    var tapDisableCount = 0
    var onProofread: ((Bool) -> Void)?
    var onLayoutConversion: (() -> Void)?
    var onUserInteraction: (() -> Void)?
    var onStatus: (() -> Void)?
    var onLearning: ((String) -> Void)?
    var suppressedKeys: Set<UInt16> = []
    var soundCache: [String: NSSound] = [:]
    init(settings: Settings, resources: URL? = Bundle.main.resourceURL,
         currentModifierFlags: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) },
         access: TextAccess = TextAccess(), replayWait: DispatchTimeInterval = .milliseconds(250),
         captureTapFocus: @escaping () -> (() -> Bool)? = {
             guard let focus = Focus.current(), !focus.secure else { return nil }
             return { focus.stillFocused() }
         },
         captureReplayDestination: @escaping () -> (() -> Bool) = {
             let focus = Focus.current()
             return { focus?.stillFocused() == true }
         }) {
        self.settings = settings
        self.currentModifierFlags = currentModifierFlags
        self.access = access
        self.replayWait = replayWait
        self.captureReplayDestination = captureReplayDestination
        self.captureTapFocus = captureTapFocus
        let root = resources ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
        endings = .init(resources: root)
        rules = AutoRules(dictionary: (try? String(contentsOf: root.appendingPathComponent("ps.dat.txt"), encoding: .utf8)) ?? "", triggers: (try? String(contentsOf: root.appendingPathComponent("triggers.dat.txt"), encoding: .utf8)) ?? "", useModernTerms: true)
        lastApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        lastInputSource = Layouts.currentID
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object:nil, queue:.main) { [weak self] _ in self?.inputSourceChanged() }
        enabledSourcesObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String), object:nil, queue:.main) { [weak self] _ in
            guard let self else { return }
            self.settings.refreshLayouts()
            self.reset()
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.appChanged() }
    }
    deinit {
        if let enabledSourcesObserver { DistributedNotificationCenter.default().removeObserver(enabledSourcesObserver) }
        if let inputSourceObserver { DistributedNotificationCenter.default().removeObserver(inputSourceObserver) }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }
    func start() {
        guard tap == nil else { return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "ru.yandex.desktop.PuntoSwitcher").isEmpty else {
            settings.keyboardBlocker = .originalPuntoRunning
            return
        }
        if let permission = KeyboardPermission.firstMissing(canTapKeys: canTapKeys) {
            settings.keyboardBlocker = .permission(permission)
            return
        }

        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                    .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
                    .otherMouseDragged, .scrollWheel, .null].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = createTap(mask: mask) else {
            settings.keyboardBlocker = .eventTapUnavailable
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            settings.keyboardBlocker = .eventTapUnavailable
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(tap)
            settings.keyboardBlocker = .eventTapUnavailable
            return
        }

        self.tap = tap
        tapSource = source
        waitingForModifierRelease = currentModifierFlags().rawValue & Shortcut.mask != 0
        settings.keyboardBlocker = nil
        settings.running = true; settings.message = "Готов к работе"; onStatus?()
        if CommandLine.arguments.contains("--diagnostics") {
            diagnosticTimer = Timer.scheduledTimer(withTimeInterval:0.1,repeats:true) { [weak self] _ in
                guard let self else { return }
                let state: [String:Any] = ["feedback":self.feedback.diagnostics,"maxCallbackMilliseconds":self.maxCallbackSeconds * 1000,"tapDisableCount":self.tapDisableCount,"pid":ProcessInfo.processInfo.processIdentifier,"busy":self.busy,"queued":self.deferredEvents.count,"inFlight":self.pendingReplay != nil,"pendingFence":String(self.pendingFence ?? 0,radix:16),"lastTag":String(self.lastTag,radix:16),"lastFence":String(self.lastFence,radix:16)]
                if let data = try? JSONSerialization.data(withJSONObject:state) { try? data.write(to:self.settings.folder.appendingPathComponent("diagnostics.json"),options:.atomic) }
            }
        }
        maintenance = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.performMaintenance()
        }
    }
    func performMaintenance() {
        settings.flushIfNeeded()
        if let tap, !CGEvent.tapIsEnabled(tap: tap) { recoverTap() }
    }
    private func canTapKeys() -> Bool {
        // Quartz can return a mixed tap with its keyboard bits removed. Probe a single key event
        // before adding the live tap, and only when the listening permission reports false.
        guard let probe = createTap(mask: 1 << CGEventType.keyDown.rawValue) else { return false }
        CFMachPortInvalidate(probe)
        return true
    }

    private func createTap(mask: CGEventMask) -> CFMachPort? {
        CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                          eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<KeyboardEngine>.fromOpaque(context).takeUnretainedValue()
            guard let result = engine.handle(type, event) else { return nil }
            return result === event ? Unmanaged.passUnretained(result) : Unmanaged.passRetained(result)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    }

    func stop() {
        feedback.hide(); pendingFeedback = nil
        lastManualRule = nil
        diagnosticTimer?.invalidate(); diagnosticTimer = nil
        maintenance?.invalidate(); maintenance = nil
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(),tapSource,.commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil; tapSource = nil; resetAfterTapGap(); settings.running = false
        releaseDeferredInput()
    }
    private func resetTaps() {
        modifierTaps.reset(); keyTaps.reset(); modifierFocus = nil; keyFocus = nil
    }
    func reset() {
        resetTaps()
        nextLayout = nil
        directSwitchTime = 0
        generation &+= 1
        justConverted = false
        buffer.reset()
        undo = nil
        owner = nil
        ownerPID = 0
        ownerSource = ""
    }
    private func resetKeyboardState() {
        reset()
        chord.reset()
        resetShortcutCapture()
    }
    private func resyncModifiers() {
        resetKeyboardState()
        waitingForModifierRelease = currentModifierFlags().rawValue & Shortcut.mask != 0
        for index in deferredEvents.indices where deferredEvents[index].event.type == .flagsChanged {
            deferredEvents[index].ignoreModifierGesture = true
        }
    }
    private func resetAfterTapGap() {
        resyncModifiers()
        readbackEpoch &+= 1
        pendingEdit = nil; pendingFeedback = nil
        inputOperation = nil
        clearPendingReplay()
        access.finish()
    }
    private func recoverTap() {
        resetAfterTapGap()
        if let tap { CGEvent.tapEnable(tap:tap,enable:true) }
        DispatchQueue.main.async { [weak self] in self?.drainInput() }
    }
    func appChanged() {
        feedback.hide(); pendingFeedback = nil
        if !deferredEvents.isEmpty, replayDestinationMatches?() == false {
            clearPendingReplay()
            discardDeferredInput()
        }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != Bundle.main.bundleIdentifier { cancelShortcutRecording() }
        if settings.value.rememberLayout, !excluded(manual:true) {
            if let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
                lastApp = app
                if let id = appLayouts[app], id != Layouts.currentID { silentSourceChange = id; _ = Layouts.select(id) }
                else { appLayouts[app] = Layouts.currentID }
            }
        }
        resyncModifiers()
    }
    func inputSourceChanged() {
        let id = Layouts.currentID
        guard id != lastInputSource else { return }
        lastInputSource = id
        resetTaps()
        guard !excluded(manual:true) else { silentSourceChange = nil; return }
        if settings.value.rememberLayout, let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier { appLayouts[app] = id }
        let silent = silentSourceChange == id
        silentSourceChange = nil
        if !silent {
            if id == settings.value.russian { sound("ru") }
            else if id == settings.value.english { sound("en") }
        }
        if !busy && !ownerSource.isEmpty && ownerSource != id { reset() }
    }
    func sound(_ event: String) {
        guard settings.value.sound, settings.value.sounds.contains(event) else { return }
        let names = ["ru":"ru", "en":"en", "selection":"replace", "auto":"switch", "undo":"reverse", "keystroke": Layouts.currentID == settings.value.russian ? "typerus" : "typeeng", "misprint":"misprint"]
        let name = names[event] ?? event
        if soundCache[name] == nil, let url = Bundle.main.url(forResource:name,withExtension:"wav") { soundCache[name] = NSSound(contentsOf:url,byReference:true) }
        soundCache[name]?.play()
    }
    func switchLayout(silent: Bool = false) {
        let target = Layouts.currentID == settings.value.english ? settings.value.russian : settings.value.english
        if silent { silentSourceChange = target }
        if !Layouts.select(target) { silentSourceChange = nil; settings.message = "Выбранная раскладка недоступна" }
    }
    func beginInputOperation() -> UInt64? {
        guard !busy else { return nil }
        operationCounter &+= 1
        inputOperation = operationCounter
        return operationCounter
    }
    @discardableResult
    func endInputOperation(_ operation: UInt64) -> Bool {
        guard inputOperation == operation else { return false }
        inputOperation = nil
        return true
    }
    func drainInput() {
        guard !busy, pendingReplay == nil else { return }
        // A protected destination must not receive synthetic input from the old queue.
        if IsSecureEventInputEnabled() {
            if !deferredEvents.isEmpty { discardDeferredInput() }
            return
        }
        if let tag = prepareReplay() {
            let timeout = DispatchWorkItem { [weak self] in self?.expireReplay(tag) }
            replayTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + replayWait, execute: timeout)
            if !access.postControl(tag) { expireReplay(tag) }
        } else if let word = pendingLearningPrompt {
            pendingLearningPrompt = nil
            DispatchQueue.main.async { [weak self] in self?.onLearning?(word) }
        }
    }
    func prepareReplay() -> Int64? {
        guard !busy, pendingReplay == nil, !deferredEvents.isEmpty else { return nil }
        replayCounter &+= 1
        let tag = TextAccess.replayBase + Int64(replayCounter)
        pendingReplay = tag
        return tag
    }
    private func clearPendingReplay() {
        pendingReplay = nil
        replayTimeout?.cancel()
        replayTimeout = nil
    }
    private func discardDeferredInput() {
        for entry in deferredEvents where entry.event.type == .keyUp {
            _ = handleKeyUp(entry.event)
        }
        deferredEvents.removeAll(keepingCapacity: true)
        replayDestinationMatches = nil
        resyncModifiers()
    }

    private func releaseDeferredInput() {
        guard !deferredEvents.isEmpty else { return }
        guard !IsSecureEventInputEnabled(), replayDestinationMatches?() == true else {
            discardDeferredInput()
            return
        }
        let pending = deferredEvents
        deferredEvents.removeAll()
        replayDestinationMatches = nil
        resyncModifiers()
        for entry in pending {
            switch entry.event.type {
            case .keyUp:
                guard handleKeyUp(entry.event) != nil else { continue }
            case .keyDown:
                if entry.event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    suppressedKeys.remove(UInt16(entry.event.getIntegerValueField(.keyboardEventKeycode)))
                }
            default: break
            }
            access.forward(entry.event)
        }
    }

    private func expireReplay(_ tag: Int64) {
        guard pendingReplay == tag else { return }
        log.error("Replay wake-up timed out; releasing input without conversion where the destination still matches")
        conversionDiagnostics.record(.keyboard, "replayTimeout")
        clearPendingReplay()
        // A late wake-up contains no user input. The original head is still in the queue.
        releaseDeferredInput()
        drainInput()
    }
    func finishEdit(_ tag: Int64, completed: Bool, direct: Bool = false) {
        guard let edit = pendingEdit, edit.tag == tag, endInputOperation(edit.operation) else { return }
        pendingEdit = nil
        if completed, let pendingFeedback, NSWorkspace.shared.frontmostApplication?.processIdentifier == pendingFeedback.pid {
            switch edit.purpose {
            case .automatic: recordConversion(automatic: true)
            case .manual(let rule):
                completeManualConversion(rule, after: edit.readback, in: edit.focus)
            case .undo(let word):
                if let word {
                    verifyEdit(edit.readback, in: edit.focus) { [weak self] in
                        guard let self else { return }
                        self.registerCancellation(word)
                        self.drainInput()
                    }
                } else {
                    clearManualRule()
                }
            }
        }
        if !direct { conversionDiagnostics.record(.replacement, completed ? "fenceReceived" : "fenceTimeout") }
        if let request = pendingFeedback { pendingFeedback = nil; showFeedback(pid:request.pid,source:request.source) }
        drainInput()
    }

    private func verifyEdit(_ readback: TextEditReadback?, in focus: Focus, confirmed: @escaping () -> Void) {
        guard let readback else {
            conversionDiagnostics.record(.replacement, "editorUnverifiable")
            return
        }
        let epoch = readbackEpoch
        // The fence runs in the tap. The application handles the posted keys on its own queue.
        let started = DispatchTime.now()
        let delays: [TimeInterval] = [0, 0.025, 0.075, 0.18]
        func check(attempt: Int) {
            DispatchQueue.main.asyncAfter(deadline: started + delays[attempt]) { [weak self] in
                guard let self, self.readbackEpoch == epoch,
                      !IsSecureEventInputEnabled(), focus.stillFocused() else { return }
                if readback.confirms(read: { focus.text(in:$0) }) {
                    self.conversionDiagnostics.record(.replacement, "editorConfirmed")
                    confirmed()
                } else if delays.indices.contains(attempt + 1) {
                    check(attempt: attempt + 1)
                } else {
                    self.conversionDiagnostics.record(.replacement, "editorUnconfirmed")
                }
            }
        }
        check(attempt: 0)
    }

    private func clearManualRule() {
        manualRuleRevision &+= 1
        lastManualRule = nil
    }

    private func completeManualConversion(_ rule: UserRule?, after readback: TextEditReadback?, in focus: Focus) {
        guard let readback else {
            // Some editors expose no readable buffer. Keep conversion available there,
            // and require actual text evidence before offering to train a rule.
            recordConversion(automatic: false)
            if rule != nil { conversionDiagnostics.record(.replacement, "editorUnverifiable") }
            return
        }
        let revision = manualRuleRevision
        verifyEdit(readback, in: focus) { [weak self] in
            guard let self else { return }
            self.recordConversion(automatic: false)
            if self.manualRuleRevision == revision { self.lastManualRule = rule }
        }
    }

    private func recordConversion(automatic: Bool) {
        settings.activity.converted(automatic: automatic)
        DispatchQueue.main.async { [weak self] in self?.onLayoutConversion?() }
    }
    func showFeedback(pid:pid_t,source:String) {
        guard settings.value.showConversionFeedback else { return }
        let text = source == settings.value.russian ? "РУ" : "A"
        DispatchQueue.main.asyncAfter(deadline:.now()+0.04) { [weak self] in
            guard let self, self.settings.running, self.settings.value.showConversionFeedback, Layouts.currentID == source, !self.excluded(manual:true) else { return }
            self.feedback.show(text,pid:pid)
        }
    }
    private func handleKeyUp(_ event: CGEvent) -> CGEvent? {
        let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if suppressedKeys.remove(key) != nil { return nil }
        return event
    }
    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            maxCallbackSeconds = max(maxCallbackSeconds,elapsed)
            if elapsed > 0.05 { log.warning("Keyboard callback exceeded 50 ms") }
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapDisableCount += 1
            conversionDiagnostics.record(.keyboard, type == .tapDisabledByTimeout ? "tapTimeout" : "tapDisabled")
            log.error("Event tap was disabled by the system")
            recoverTap()
            return event
        }
        let tag = event.getIntegerValueField(.eventSourceUserData)
        lastTag = tag
        if type == .null, tag >= TextAccess.fenceBase && tag < TextAccess.fenceBase + 0x100000000 {
            lastFence = tag
            finishEdit(tag, completed: true)
            return nil
        }
        if type == .null, TextAccess.replayRange.contains(tag) {
            guard tag == pendingReplay else { return nil }
            clearPendingReplay()
            guard !busy else { return nil }
            guard !IsSecureEventInputEnabled() else {
                discardDeferredInput()
                return nil
            }
            let next = deferredEvents.removeFirst()
            if deferredEvents.isEmpty { replayDestinationMatches = nil }
            defer { DispatchQueue.main.async { [weak self] in self?.drainInput() } }
            guard let restored = access.forwardedEvent(next.event) else {
                return next.event
            }
            return handleInput(restored.type, restored, replayed: true, ignoreModifierGesture: next.ignoreModifierGesture)
        }
        if tag == TextAccess.marker || type == .null { return event }
        return handleInput(type, event, replayed: false, ignoreModifierGesture: false)
    }

    // A native early edit has already committed. Let letters waiting in the
    // tap continue in the new layout before the synchronous system switch.
    private func scheduleLayout(_ id: String, source: TISInputSource, from: String, focus: Focus) {
        // One short drain of the tap, never a timer restarted on every letter.
        let deadline = DispatchTime.now() + .milliseconds(3)
        nextLayout = PendingLayout(id:id, source:source, from:from, focus:focus, deadline:deadline)
        DispatchQueue.main.asyncAfter(deadline:deadline) { [weak self] in
            guard let self, self.nextLayout?.deadline == deadline else { return }
            self.commitLayout()
        }
    }

    private func commitLayout() {
        guard let change = nextLayout else { return }
        nextLayout = nil
        guard !IsSecureEventInputEnabled(), change.focus.stillFocused() else { reset(); return }
        let current = Layouts.currentID
        guard current == change.from || current == change.id else { reset(); return }
        guard selectLayout(change.id, source:change.source, current:current, automatic:true) else { reset(); return }
        directSwitchTime = DispatchTime.now().uptimeNanoseconds
    }

    private func selectLayout(_ id: String, source: TISInputSource?, current: String, automatic: Bool) -> Bool {
        if !id.isEmpty && id == current { return true }
        if automatic { silentSourceChange = id }
        if let source, TISSelectInputSource(source) == noErr { return true }
        silentSourceChange = nil
        diagnose(.replacement, "inputSourceUnavailable", source:id)
        settings.message = "Выбранная раскладка недоступна"
        return false
    }

    private func handleInput(_ type: CGEventType, _ event: CGEvent, replayed: Bool, ignoreModifierGesture: Bool) -> CGEvent? {
        if [.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel].contains(type) { onUserInteraction?() }
        var ignoreModifierGesture = ignoreModifierGesture
        if replayed || busy || pendingReplay != nil || !deferredEvents.isEmpty { resetTaps() }
        if !replayed, type == .flagsChanged, waitingForModifierRelease || IsSecureEventInputEnabled() {
            ignoreModifierGesture = true
            waitingForModifierRelease = event.flags.rawValue & Shortcut.mask != 0
        }
        if busy || (!replayed && (pendingReplay != nil || !deferredEvents.isEmpty)) {
            if let copy = event.copy() {
                let entry = (copy, ignoreModifierGesture)
                if deferredEvents.isEmpty { replayDestinationMatches = captureReplayDestination() }
                deferredEvents.append(entry)
                return nil
            }
        }
        if let change = nextLayout {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            // Carbon key codes before Tab are printable except for Return.
            let printable = type == .keyDown && (0..<Int64(kVK_Tab)).contains(code) && code != kVK_Return &&
                event.flags.intersection([.maskControl,.maskCommand,.maskAlternate]).isEmpty
            if (!printable && type != .keyUp) || DispatchTime.now() >= change.deadline { commitLayout() }
        }
        if [.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel].contains(type) {
            if !buffer.text.isEmpty { diagnose(.buffer, "pointerReset", word: buffer.text) }
            if settings.recording != nil { cancelShortcutRecording() }
            reset(); chord.reset(); return event
        }
        if type == .keyUp {
            let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if !replayed, !IsSecureEventInputEnabled() {
                if settings.recording != nil, let candidate = captureTaps.release(key:key,at:event.timestamp) {
                    receiveCapture(candidate)
                } else if settings.recording == nil, (keyTaps.heldKey != nil || keyTaps.pending != nil || modifierTaps.heldKey != nil || modifierTaps.pending != nil), !excluded(manual:true) {
                    modifierTaps.reset(); modifierFocus = nil
                    if let candidate = keyTaps.release(key:key,at:event.timestamp) {
                        if candidate.isDoubleTap {
                            let focusMatches = keyFocus?() == true
                            keyFocus = nil
                            if focusMatches, let index = settings.value.shortcuts.firstIndex(of:candidate) { command(index) }
                        } else { keyFocus = captureTapFocus() }
                    } else { keyFocus = nil }
                }
            } else { resetTaps(); resetShortcutCapture() }
            return handleKeyUp(event)
        }
        let secure = IsSecureEventInputEnabled()
        if ignoreModifierGesture || secure {
            if secure { conversionDiagnostics.record(.keyboard, "secureInput") }
            resetKeyboardState(); return event
        }
        // Mouse drags and releases must stay in replay order, but are never
        // shortcut strokes. Pass them through even while recording a shortcut.
        guard type == .keyDown || type == .flagsChanged else { return event }
        let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags = event.flags.rawValue & Shortcut.mask
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { suppressedKeys.remove(key) }
        if settings.recording != nil {
            if replayed { resetShortcutCapture(); return event }
            resetTaps()
            if type == .flagsChanged {
                captureModifier(key:key,rawFlags:event.flags.rawValue,at:event.timestamp)
                return event
            } else if type == .keyDown {
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
                if key == 53 { cancelShortcutRecording(); suppressedKeys.insert(key); return nil }
                captureTimer?.cancel(); captureTimer = nil
                let candidate = shortcutRecorder.keyPressed(key,flags:flags)
                if captureTaps.heldKey != nil { captureTaps.reset() }
                captureOrdinaryChord = flags != 0
                captureTaps.press(candidate,at:event.timestamp)
                settings.recordingPreview = shortcutLabel(candidate) + " …"
                suppressedKeys.insert(key)
            }
            return nil
        }
        // Use the same app profile and PID for this event. Edits still recheck
        // the focused field immediately before replacing text.
        let application = NSWorkspace.shared.frontmostApplication
        let mode = settings.appMode(for: application?.bundleIdentifier ?? "")
        let boundary = WordBoundary(key: key)
        if !mode.manualEnabled {
            if type == .keyDown, let boundary { diagnose(.boundary, "appPaused", boundary: boundary.rawValue) }
            reset(); chord.reset(); return event
        }
        if type == .flagsChanged {
            // Releasing/re-pressing a chord's own modifier is allowed between taps.
            // Any different modifier interrupts an ordinary-key pair.
            if let stroke = keyTaps.heldStroke ?? keyTaps.pending,
               !chordModifierBelongs(to:stroke,key:key,flags:flags) {
                keyTaps.reset(); keyFocus = nil
            }
            let combo = chord.changed(flags)
            if !replayed, settings.value.shortcuts.contains(where: { $0.physicalModifier != nil }) {
                handleModifierTap(key:key,rawFlags:event.flags.rawValue,at:event.timestamp)
            }
            if let combo, let index = settings.value.shortcuts.firstIndex(where: { $0.key == nil && $0.modifiers == combo && $0.enabled }) {
                // Do not run a legacy aggregate shortcut over an explicit physical binding.
                if !settings.value.shortcuts.contains(where: { $0.physicalModifier?.flag == combo }) { command(index) }
            }
            return event
        }
        guard type == .keyDown else { return event }
        modifierTaps.reset(); modifierFocus = nil
        chord.keyPressed()
        if let index = settings.value.shortcuts.firstIndex(where: { $0.key == key && $0.modifiers == flags && $0.physicalModifier == nil && $0.enabled && (!replayed || !$0.isDoubleTap) }) {
            commitLayout()
            suppressedKeys.insert(key)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                let binding = settings.value.shortcuts[index]
                if binding.isDoubleTap { keyTaps.press(binding,at:event.timestamp) }
                else { keyTaps.reset(); keyFocus = nil; command(index) }
            }
            return nil
        }
        keyTaps.reset(); keyFocus = nil
        guard flags & (Shortcut.command | Shortcut.control) == 0 else {
            if !buffer.text.isEmpty { diagnose(.buffer, "modifiedKeyReset", word: buffer.text) }
            reset(); return event
        }
        let pid = application?.processIdentifier ?? 0
        let current = Layouts.currentSource
        if let change = nextLayout {
            if change.focus.pid != pid || (current.id != change.from && current.id != change.id) {
                reset()
            } else if current.id == change.id {
                // A manual switch to the intended layout already fulfilled the request.
                nextLayout = nil
                directSwitchTime = DispatchTime.now().uptimeNanoseconds
            }
        }
        let layout = nextLayout.map { (id:$0.id, source:$0.source) } ?? current
        let source = layout.id
        if ownerPID != pid || (!ownerSource.isEmpty && ownerSource != source) {
            if !buffer.text.isEmpty { diagnose(.buffer, "inputContextChanged", word: buffer.text, source: source) }
            reset()
        }
        if key == 51 { justConverted = false; buffer.backspace(cancelAuto: settings.value.cancelKeys.contains(key)); undo = nil; return event }
        if [117,123,124,125,126,53,115,119,116,121].contains(key) {
            if !buffer.text.isEmpty { diagnose(.buffer, "navigationReset", word: buffer.text, source: source) }
            reset()
            if settings.value.cancelKeys.contains(key) { buffer.cancelAuto(); ownerPID = pid; ownerSource = source }
            return event
        }
        guard source == settings.value.english || source == settings.value.russian else {
            if let boundary { diagnose(.boundary, "unsupportedInputSource", boundary: boundary.rawValue, source: source) }
            reset(); return event
        }
        if buffer.text.isEmpty {
            owner = Focus.current(); ownerPID = pid; ownerSource = source
            if owner?.secure == true {
                conversionDiagnostics.record(.keyboard, "secureInput")
                reset(); return event
            }
        }
        let automaticEnabled = settings.value.canConvertLayout && mode.automaticEnabled(global:settings.value.automatic)
        if let boundary {
            if boundary == .space { settings.activity.typed(1) }
            let word = buffer.text
            switch convertAtBoundary(word, key: key, flags: event.flags, boundary: boundary, source: source, automaticEnabled: automaticEnabled) {
            case .consume:
                suppressedKeys.insert(key)
                return nil
            case .passBoundary: return event
            case .skipped: break
            }
            buffer.boundary(boundary.separator)
            if var previous = undo, previous.suffix.isEmpty { previous.suffix = boundary.separator; undo = previous } else { undo = nil }
            if boundary != .space {
                let lastEdit = undo
                reset()
                undo = lastEdit
            }
            return event
        }
        // CGEvent's Unicode payload can be empty or left in the previous layout.
        // The original obtains text from keycode + modifiers + the active TIS layout.
        let text = Layouts.translate(key, flags: event.flags, source: layout.source)
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { reset(); return event }
        // Preserve the physical event and its flags. Only replace stale Unicode
        // while switching or for events timestamped before the switch completed.
        if nextLayout != nil || directSwitchTime != 0 {
            if nextLayout == nil && event.timestamp > directSwitchTime {
                directSwitchTime = 0
            } else if (nextLayout != nil || event.timestamp != 0), ownerPID == pid, ownerSource == source {
                let units = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)
            }
        }
        extendUndo(with: text)
        justConverted = false
        buffer.append(text); settings.activity.typed(text.count); sound("keystroke")
        // The trigger has not reached the editor. Commit the prefix correction
        // inside this callback so the next key cannot overtake the edit.
        if automaticEnabled, !buffer.cancelled,
           shouldAutomaticallyConvert(buffer.text,completed:false,source:source), let owner {
            let word = buffer.text, after = convert(word)
            let delivered = String(word.dropLast(text.count))
            if word != after, performTyped(before:delivered,after:after,suffix:"",appendKey:nil,focus:owner,purpose:.automatic,undoBefore:word) == .consume {
                suppressedKeys.insert(key)
                return nil
            }
        }
        return event
    }
    func extendUndo(with text: String) {
        if var previous = undo, previous.suffix.isEmpty {
            let toRussian = previous.source == settings.value.russian
            let pc = settings.value.russian.contains("Win")
            let restore = { LayoutConversion.convert($0,toRussian:toRussian,pc:pc) }
            previous.before += previous.automatic ? TrailingPunctuation.originalContinuation(text, convert: restore) : restore(text)
            previous.after += text
            if previous.automatic {
                if previous.after.last == "," || previous.after.last == "." {
                    let count = previous.after.reversed().prefix { $0 == "," || $0 == "." }.count
                    previous.learningWord = String(previous.before.dropLast(count))
                } else {
                    previous.learningWord = previous.before
                }
            }
            undo = previous
        } else { undo = nil }
    }

    private enum WordBoundary: String {
        case space, enter, tab

        init?(key: UInt16) {
            switch key {
            case 49: self = .space
            case 36,76: self = .enter
            case 48: self = .tab
            default: return nil
            }
        }

        var separator: String {
            switch self {
            case .space: return " "
            case .enter: return "\n"
            case .tab: return "\t"
            }
        }
    }

    private enum InputDisposition { case skipped, consume, passBoundary }

    private func convertAtBoundary(_ word: String, key: UInt16, flags: CGEventFlags, boundary: WordBoundary, source: String, automaticEnabled: Bool) -> InputDisposition {
        guard !word.isEmpty else { return .skipped }
        let reason: String?
        if justConverted { reason = "justConverted" }
        else if buffer.cancelled { reason = "cancelled" }
        else if settings.value.noTabEnter && boundary != .space { reason = "disabledBoundary" }
        else if !automaticEnabled { reason = "automaticDisabled" }
        else { reason = nil }
        if let reason {
            diagnose(.boundary, reason, word: word, boundary: boundary.rawValue, source: source)
            return .skipped
        }
        guard word.count < 32 else {
            diagnose(.boundary, "wordTooLong", word: word, boundary: boundary.rawValue, source: source)
            return .skipped
        }
        guard let candidate = boundaryCandidate(word, boundary: boundary.rawValue, source: source) else { return .skipped }
        guard let owner else {
            diagnose(.boundary, "focusChanged", word: word, boundary: boundary.rawValue, source: source)
            return .skipped
        }
        let converted = convert(candidate.word) + candidate.suffix
        guard converted != word else {
            diagnose(.boundary, "unchangedAfterMapping", word: word, boundary: boundary.rawValue, source: source)
            return .skipped
        }
        return performTyped(before:word,after:converted,suffix:"",appendKey:key,appendFlags:flags,focus:owner,purpose:.automatic,learningWord:candidate.word)
    }

    func boundaryCandidate(_ word: String, boundary: String, source: String) -> (word: String, suffix: String)? {
        // Punctuation can be a literal suffix or part of the word. Reuse only
        // the rule lookup within this boundary, never the final conversion veto.
        var decisions: [String: AutoRules.Decision] = [:]
        return TrailingPunctuation.conversionCandidate(word, isRussianWord: {
            ownerSource == settings.value.english && endings.contains(convert($0))
        }, decision: { candidate in
            if let known = decisions[candidate] { return known }
            let result = ruleDecision(candidate, completed: true)
            decisions[candidate] = result
            return result
        }, shouldConvert: { candidate in
            shouldAutomaticallyConvert(candidate, completed: true, boundary: boundary, source: source,
                                       knownDecision: decisions[candidate])
        })
    }

    private func ruleDecision(_ word: String, completed: Bool) -> AutoRules.Decision {
        rules.decision(for: normalize(word), completed: completed, userRules: settings.value.rules,
                       typedWord: word, pc: settings.value.russian.contains("Win"))
    }

    func shouldAutomaticallyConvert(_ word: String, completed: Bool, boundary: String? = nil, source: String? = nil,
                                    knownDecision: AutoRules.Decision? = nil) -> Bool {
        guard !word.isEmpty else { return false }
        guard word.count < 32 else {
            if completed { diagnose(.boundary, "wordTooLong", word: word, boundary: boundary, source: source) }
            return false
        }
        // extendUndo tracks the same word through the rest of an early conversion.
        // Re-running the dictionary or a broad user rule can switch it back on
        // every character. A separator, edit or focus change ends that identity.
        if let undo, undo.automatic, undo.suffix.isEmpty {
            if completed { diagnose(.boundary, "justConverted", word:word, boundary:boundary, source:source) }
            return false
        }
        let decision = knownDecision ?? ruleDecision(word, completed: completed)
        if completed || decision != .triggerMissing {
            diagnose(completed ? .boundary : .whileTyping, decision.rawValue, word: word, boundary: boundary, source: source)
        }
        guard decision.converts else { return false }
        if completed, decision == .dictionaryAllows {
            let target = ownerSource == settings.value.english ? settings.value.russian : settings.value.english
            // Original autocorrectWordLayout rejects a word that is also incorrect
            // in the destination layout, and plays the misprint sound (0x10003eec3).
            if rules.shouldConvert(normalize(convert(word),source:target),completed:true,userRules:[]) {
                diagnose(.boundary, "destinationRuleAlsoConverts", word: word, boundary: boundary, source: source)
                sound("misprint"); return false
            }
        }
        return true
    }

    private func diagnose(_ stage: ConversionDiagnostics.Stage, _ reason: String, word: String? = nil,
                          boundary: String? = nil, source: String? = nil) {
        guard conversionDiagnostics.isRecording else { return }
        guard !IsSecureEventInputEnabled() else {
            conversionDiagnostics.record(.keyboard, "secureInput")
            return
        }
        let application = NSWorkspace.shared.frontmostApplication
        guard application?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let mode = application?.bundleIdentifier.map(settings.appMode(for:)) ?? .global
        let context = ConversionDiagnostics.Context(
            application: application?.bundleIdentifier, inputSource: source ?? Layouts.currentID,
            appMode: mode.rawValue,
            automaticEnabled: settings.value.canConvertLayout && mode.automaticEnabled(global: settings.value.automatic),
            focusedElementExposed: owner.map { $0.element != nil })
        conversionDiagnostics.record(stage, reason, context: context, boundary: boundary, wordLength: word?.count,
                                     endsInPunctuation: word?.last.map(\.isPunctuation))
    }

    func conversionReport(example: String) throws -> Data {
        try conversionDiagnostics.report(configuration: .init(
            englishInputSource: settings.value.english, russianInputSource: settings.value.russian,
            automaticByDefault: settings.value.automatic, noTabEnter: settings.value.noTabEnter,
            noRepeatCorrection: settings.value.noRepeatCorrection, cancellationKeys: settings.value.cancelKeys.sorted(),
            bundledRuleCount: rules.count, enabledUserRuleCount: settings.value.rules.filter(\.enabled).count,
            keyboardRunning: settings.running, keyboardBlocker: settings.keyboardBlocker.map { String(describing: $0) },
            tapDisableCount: tapDisableCount, maxKeyboardCallbackMilliseconds: maxCallbackSeconds * 1000), example: example)
    }
    func normalize(_ word: String, source: String? = nil) -> String {
        guard (source ?? ownerSource) == settings.value.russian, settings.value.russian == "com.apple.keylayout.Russian" else { return word }
        return LayoutConversion.normalizeRussian(word)
    }
    func convert(_ word: String) -> String { LayoutConversion.convert(word,toRussian:ownerSource == settings.value.english,pc:settings.value.russian.contains("Win")) }
    var currentMode: AppMode {
        settings.appMode(for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }
    var automaticEnabled: Bool {
        settings.value.canConvertLayout && currentMode.automaticEnabled(global:settings.value.automatic)
    }
    func excluded(manual: Bool) -> Bool {
        manual ? !currentMode.manualEnabled : !automaticEnabled
    }
    func beginShortcutRecording(_ index: Int) {
        resetShortcutCapture(); resetTaps(); chord.reset()
        settings.recording = index
    }
    func cancelShortcutRecording() {
        settings.recording = nil
        resetShortcutCapture()
    }
    private func resetShortcutCapture() {
        captureTimer?.cancel(); captureTimer = nil; captureCandidate = nil
        captureTaps.reset(); shortcutRecorder.reset(); captureOrdinaryChord = false
        if settings.recordingPreview != nil { settings.recordingPreview = nil }
    }
    private func receiveCapture(_ shortcut: Shortcut) {
        guard let index = settings.recording else { return }
        captureTimer?.cancel(); captureTimer = nil
        if shortcut.isDoubleTap { saveShortcut(shortcut); return }
        captureCandidate = shortcut
        settings.recordingPreview = shortcutLabel(shortcut) + " …"
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.settings.recording == index, self.captureCandidate == shortcut else { return }
            self.saveShortcut(shortcut)
        }
        captureTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(KeyTapSequence.gap)),execute:timer)
    }
    private func chordModifierBelongs(to stroke: Shortcut, key: UInt16, flags: UInt64) -> Bool {
        guard let physical = PhysicalModifier(rawValue:key) else { return false }
        return stroke.modifiers & physical.flag != 0 && flags & ~stroke.modifiers == 0
    }
    private func captureModifier(key: UInt16, rawFlags: UInt64, at timestamp: UInt64) {
        let flags = rawFlags & Shortcut.mask
        // A modifier released after a normal key is part of that chord, not a second tap.
        if captureOrdinaryChord || (captureCandidate?.key != nil && captureCandidate?.physicalModifier == nil) {
            if let stroke = captureTaps.heldStroke ?? captureTaps.pending ?? captureCandidate,
               chordModifierBelongs(to:stroke,key:key,flags:flags) {
                if flags == 0 { captureOrdinaryChord = false; shortcutRecorder.reset() }
                return
            }
            resetShortcutCapture()
        }
        let legacy = shortcutRecorder.changed(flags)
        if let legacy, legacy.modifiers.nonzeroBitCount > 1 { saveShortcut(legacy); return }
        switch PhysicalModifier.transition(key:key,rawFlags:rawFlags) {
        case .pressed(let stroke):
            captureTimer?.cancel(); captureTimer = nil
            captureTaps.press(stroke,at:timestamp)
            settings.recordingPreview = shortcutLabel(stroke) + " …"
        case .released(let stroke):
            if let key = stroke.key, let candidate = captureTaps.release(key:key,at:timestamp) { receiveCapture(candidate) }
        case .interrupted:
            captureTimer?.cancel(); captureTimer = nil; captureTaps.reset(); captureCandidate = nil
        }
    }
    private func handleModifierTap(key: UInt16, rawFlags: UInt64, at timestamp: UInt64) {
        switch PhysicalModifier.transition(key:key,rawFlags:rawFlags) {
        case .pressed(let stroke):
            if settings.value.shortcuts.contains(where: { $0.physicalModifier != nil && $0.baseStroke == stroke }) {
                modifierTaps.press(stroke,at:timestamp)
            } else { modifierTaps.reset(); modifierFocus = nil }
        case .released(let stroke):
            guard let key = stroke.key, let candidate = modifierTaps.release(key:key,at:timestamp) else { modifierFocus = nil; return }
            if let index = settings.value.shortcuts.firstIndex(of:candidate) {
                let allowed = !candidate.isDoubleTap || modifierFocus?() == true
                modifierFocus = nil
                if allowed { modifierTaps.reset(); chord.reset(); command(index) }
            } else if !candidate.isDoubleTap { modifierFocus = captureTapFocus() }
            else { modifierFocus = nil }
        case .interrupted: modifierTaps.reset(); modifierFocus = nil
        }
    }
    func saveShortcut(_ shortcut: Shortcut) {
        defer { cancelShortcutRecording(); chord.reset(); resetTaps() }
        guard let index = settings.recording else { return }
        if settings.value.shortcuts.enumerated().contains(where: { $0.offset != index && $0.element.conflicts(with:shortcut) }) { settings.message = "Это сочетание уже назначено другой команде"; return }
        settings.value.shortcuts[index] = shortcut
    }
    func command(_ index: Int) {
        guard !busy, !excluded(manual:true), !IsSecureEventInputEnabled() else { return }
        switch index {
        case 0: settings.value.automatic.toggle(); reset(); onStatus?()
        case 3: switchLayout(); reset()
        case 4,5:
            guard settings.value.lunaEnabled else { return }
            let generation = self.generation
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation, !IsSecureEventInputEnabled(),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.onProofread?(index == 4)
            }
        default:
            // A focus change or a new keystroke must invalidate a delayed command.
            guard let operation = beginInputOperation() else { return }
            let generation = self.generation
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            DispatchQueue.main.asyncAfter(deadline:.now()+0.025) { [weak self] in
                guard let self, self.endInputOperation(operation) else { return }
                if self.generation == generation, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                    self.manualConversion(changeCase:index == 2)
                }
                self.drainInput()
            }
        }
    }
    func manualConversion(changeCase: Bool) {
        guard changeCase || settings.value.canConvertLayout else {
            settings.message = Preferences.unsupportedConversionMessage
            return
        }
        guard !busy, !IsSecureEventInputEnabled(), let focus = Focus.current(preferSpotlight:true), !focus.secure else { return }
        if let selection = focus.selected, !selection.isEmpty, changeCase || !focus.terminal || buffer.convertible.isEmpty {
            replaceSelection(selection, focus:focus, changeCase:changeCase)
            return
        }
        // Clicks / navigation invalidate the physical buffer, so a pointer selection
        // in an opaque renderer must use the original's clipboard acquisition path.
        if changeCase || (undo == nil && buffer.convertible.isEmpty) {
            guard let operation = beginInputOperation() else { return }
            let generation = self.generation
            access.copySelection(from:focus) { [weak self] selection in
                guard let self, self.endInputOperation(operation) else { return }
                if let selection, self.generation == generation, focus.stillFocused() {
                    self.replaceSelection(selection, focus:focus, changeCase:changeCase)
                }
                self.drainInput()
            }
            return
        }
        guard !changeCase else { return }
        if let undo, undo.focus.stillFocused() {
            self.undo = nil
            performTyped(before:undo.after,after:undo.before,suffix:undo.suffix,appendKey:nil,focus:focus,
                         purpose:.undo(learn:undo.automatic ? (undo.learningWord ?? undo.before) : nil),targetSource:undo.source)
            return
        }
        guard let owner, owner.stillFocused(), !buffer.convertible.isEmpty else { settings.message = "Нет выделения или набранного слова для конвертации"; return }
        let word = buffer.convertible, suffix = buffer.suffix
        if suffix.isEmpty { diagnose(.whileTyping, "manualBeforeBoundary", word: word) }
        let after = convert(word)
        let rule = manualLearningRule(before: word, after: after)
        performTyped(before:word,after:after,suffix:suffix,appendKey:nil,focus:focus,purpose:.manual(rule))
    }
    func manualLearningRule(before: String, after: String) -> UserRule? {
        guard before != after, !before.isEmpty, before.count < 32,
              !after.isEmpty, after.allSatisfy(\.isLetter) else { return nil }
        return UserRule(text:before,caseSensitive:true,switches:true)
    }

    func rememberLastManualCorrection() {
        guard let rule = lastManualRule, !IsSecureEventInputEnabled() else { return }
        lastManualRule = nil
        settings.saveExactRule(rule)
    }
    private func replaceSelection(_ selection: String, focus: Focus, changeCase: Bool) {
        let pc = settings.value.russian.contains("Win")
        let replacement = changeCase ? LayoutConversion.changeCase(selection) : LayoutConversion.selection(selection,pc:pc)
        guard replacement != selection, !IsSecureEventInputEnabled(), focus.stillFocused(),
              let operation = beginInputOperation() else { return }
        reset()
        let generation = self.generation
        let manualRule = changeCase ? nil : manualLearningRule(before:selection,after:replacement)
        let readback: TextEditReadback?
        if manualRule != nil, let range = focus.range, range.length == selection.utf16.count {
            readback = TextEditReadback(start:range.location, before:selection, after:replacement) { focus.text(in:$0) }
        } else {
            readback = nil
        }
        if !changeCase { clearManualRule() }
        // AX setters can report success without generating editor input events.
        // Command-V follows the same editor path as the original, including undo.
        access.paste(replacement,into:focus) { [weak self] ok in
            guard let self, self.endInputOperation(operation) else { return }
            defer { self.drainInput() }
            if ok {
                self.sound("selection")
                if !changeCase && self.generation == generation && focus.stillFocused() {
                    self.completeManualConversion(manualRule, after: readback, in: focus)
                    if self.settings.value.switchAfterSelection { self.switchLayout(silent:true); self.showFeedback(pid:focus.pid,source:Layouts.currentID) }
                }
            }
        }
    }
    func registerCancellation(_ word: String) {
        // PuntoUndoManager registerCancellation: learns on the second cancellation,
        // ignores words shorter than three UTF-16 units and persists pending counts.
        guard automaticEnabled, settings.value.learning || settings.value.showLearningPrompt else {
            settings.value.learningCounts.removeAll(); return
        }
        guard word.utf16.count >= 3 else { return }
        let count = settings.value.learningCounts[word,default:0] + 1
        settings.value.learningCounts[word] = count
        guard count >= 2 else { return }
        if settings.value.learning { learn(word) }
        else if settings.value.showLearningPrompt { pendingLearningPrompt = word }
    }
    func resolveLearningPrompt(for word: String, accepted: Bool, suppressFuturePrompts: Bool) {
        if accepted {
            settings.value.learning = true
            learn(word)
        } else {
            settings.value.learningCounts.removeValue(forKey: word)
        }
        if suppressFuturePrompts { settings.value.showLearningPrompt = false }
    }
    private func learn(_ word: String) {
        settings.saveExactRule(UserRule(text:word,caseSensitive:true))
    }
    @discardableResult
    private func performTyped(before: String, after: String, suffix: String, appendKey: UInt16?,
                              appendFlags: CGEventFlags = [], focus: Focus,
                              purpose: EditPurpose, targetSource: String? = nil, undoBefore: String? = nil, learningWord: String? = nil) -> InputDisposition {
        let automatic = purpose.isAutomatic
        guard !busy, before != after, focus.stillFocused(), !IsSecureEventInputEnabled() else {
            diagnose(.replacement, busy ? "keyboardBusy" : "replacementPreconditionFailed")
            return .skipped
        }
        // Never erase a selection in a normal editor as though it were the buffered tail.
        if !automatic, let selected = focus.selected, !selected.isEmpty, !focus.terminal { reset(); return .skipped }
        let typedTail = before + suffix
        var readback: TextEditReadback?
        if !automatic, !focus.terminal, focus.editable, let range = focus.range {
            guard range.length == 0, range.location >= typedTail.utf16.count else { reset(); return .skipped }
            let start = range.location - typedTail.utf16.count
            if let tail = focus.text(in:CFRange(location:start,length:typedTail.utf16.count)) {
                guard let observation = TextEditReadback(start:start, before:typedTail, after:after+suffix, read:{ _ in tail }) else {
                    reset()
                    return .skipped
                }
                readback = observation
            }
        }
        let source = ownerSource.isEmpty ? Layouts.currentID : ownerSource
        let target = targetSource ?? (source == settings.value.english ? settings.value.russian : settings.value.english)
        let keepsBoundary = suffix == "\n" || suffix == "\t"
        var originalCaret: CFRange?
        if !automatic, keepsBoundary || focus.spotlightSearch {
            // A Return or Tab can submit text or move focus. Undo only a delimiter
            // verified in the same editor, and leave the delimiter in place.
            guard (!keepsBoundary || focus.editable),
                  let caret = focus.selectTypedTail(typedTail, preserving: keepsBoundary ? suffix : "") else {
                diagnose(.replacement, "typedTailUnavailable")
                settings.message = keepsBoundary ? "Не удалось отменить исправление в этом поле" : "Не удалось выделить набранное слово в Spotlight"
                return .skipped
            }
            originalCaret = caret
        }
        guard let operation = beginInputOperation() else {
            if let originalCaret { _ = focus.setSelection(originalCaret) }
            return .skipped
        }
        let replacement = after + (keepsBoundary ? "" : suffix)
        var direct = false
        let layout = Layouts.enabledSource(target)
        if originalCaret == nil, layout != nil {
            let result = focus.replaceTail(typedTail, with:replacement)
            switch result {
            case .applied: direct = true
            case .replay: break
            case .stale, .uncertain:
                // An early correction includes the intercepted key. Do not send it twice.
                let consume = !focus.stillFocused() || (result == .uncertain && appendKey == nil)
                endInputOperation(operation)
                reset()
                diagnose(.replacement, "editorChanged")
                drainInput()
                return consume ? .consume : .skipped
            }
        }
        let layoutReady: Bool
        if direct, automatic, appendKey == nil, source != target, let layout {
            scheduleLayout(target, source:layout, from:source, focus:focus)
            layoutReady = true
        } else {
            layoutReady = selectLayout(target, source:layout, current:Layouts.currentID, automatic:automatic)
        }
        if !layoutReady && !direct {
            if let originalCaret { _ = focus.setSelection(originalCaret) }
            endInputOperation(operation)
            drainInput()
            return .skipped
        }
        fenceCounter &+= 1
        let fence = TextAccess.fenceBase + fenceCounter
        if case .manual = purpose { clearManualRule() }
        pendingEdit = (fence, operation, purpose, focus, readback)
        pendingFeedback = (focus.pid,target)
        diagnose(.replacement, purpose.diagnosticReason, word: undoBefore ?? before, source:source)
        if direct {
            diagnose(.replacement, "directReplacement", source:target)
        } else {
            if originalCaret == nil { access.erase(typedTail.count) }
            access.replay(replacement, layout:target)
        }
        if keepsBoundary { access.key(124) }
        if !direct, let appendKey { access.key(appendKey, flags: appendFlags) }
        buffer.reset(); owner = focus; ownerSource = target
        ownerPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? focus.pid
        let ending = suffix + (appendKey.flatMap(WordBoundary.init(key:))?.separator ?? "")
        if appendKey == nil && suffix.isEmpty { buffer.append(after) }
        else if appendKey == 49 || suffix == " " { buffer.append(after); buffer.boundary(ending) }
        if settings.value.noRepeatCorrection && !buffer.text.isEmpty { buffer.cancelAuto() }
        justConverted = true
        undo = (undoBefore ?? before,after,ending,focus,source,automatic,learningWord)
        sound(automatic ? "auto" : "undo")
        if layoutReady { settings.message = "Готов к работе" }
        else { reset() }
        // AX already confirmed the edit. Nothing was posted, so there is no
        // synthetic input to wait for. Keep the physical Space/Return/Tab pair.
        if direct {
            if layoutReady && nextLayout == nil && source != target { directSwitchTime = DispatchTime.now().uptimeNanoseconds }
            finishEdit(fence, completed:true, direct:true)
            return appendKey == nil ? .consume : .passBoundary
        }
        if !access.postControl(fence) { finishEdit(fence, completed: false) }
        // A fence passes the same tap after every replacement event. Later physical
        // input is queued until then, so fast typing cannot overtake the replacement.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8) { [weak self] in
            guard let self, self.pendingFence == fence else { return }
            self.log.error("Replacement fence timed out; releasing queued input")
            self.finishEdit(fence, completed: false)
        }
        return .consume
    }
}
