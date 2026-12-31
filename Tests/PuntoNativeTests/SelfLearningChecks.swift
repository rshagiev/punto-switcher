import AppKit
import PuntoCore

// This check target feeds events directly to KeyboardEngine without changing macOS.
private var secureInputEnabled = false
func IsSecureEventInputEnabled() -> Bool { secureInputEnabled }

@main
struct SelfLearningChecks {
    let folder: URL
    let resources: URL

    static func main() {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let resources = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let checks = SelfLearningChecks(folder: folder, resources: resources)
        do {
            if CommandLine.arguments.dropFirst(3).first == "--input-soak" {
                try checks.testInputSoak()
                return
            }
            try checks.testRangeReadback()
            try checks.testTerminalReplay()
            try checks.testSystemLayouts()
            try checks.testIdleSettingsAndRetry()
            try checks.testPointerPassThroughDuringRecording()
            try checks.testModernTerms()
            try checks.testOneAutomaticSwitchPerWord()
            try checks.testEarlyCorrectionKeepsPunctuationInUndo()
            try checks.testModifierChordFiresOnlyOnFinalRelease()
            try checks.testShortcutTapRecordingAndExecution()
            try checks.testTapInterruptionDiscardsIncompleteShortcut()
            try checks.testObsoleteReplayDoesNotCompleteNewReplay()
            try checks.testReplayKeepsQueueOrderWhenBusyAgain()
            try checks.testMissingReplayReleasesInput()
            try checks.testMissingReplayKeepsInputAtTheOriginalDestination()
            try checks.testStaleOperationCannotReleaseNewOperation()
            try checks.testReplayDoesNotPostIntoSecureInput()
            try checks.testSecureInputBypassesRecording()
            try checks.testEnabledLearningPersistsCountAndPreventsConversionAfterSecondCancellation()
            try checks.testLearningPromptDeliversOnceAndAcceptingItCreatesAnException()
            try checks.testDecliningResetsCountAndSuppressionStopsFuturePrompts()
            try checks.testLearnedRussianSpellingKeepsMatchingAfterReload()
            try checks.testReadbackDistinguishesDeliveryFromEditorChange()
            try checks.testBoundaryDecisions()
            try checks.testRememberedManualCorrectionBecomesAnExactRule()
            try checks.testConversionDiagnosticsAreOptInAndExportInOrder()
            print("PASS: modifier chords, event tap recovery, Secure Input, self-learning and diagnostic export")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    func testRangeReadback() throws {
        var requests: [CFRange] = []
        let start = 1_000_000
        let observation = TextEditReadback(start:start,before:"ghbdtn ",after:"привет ") {
            requests.append($0)
            return "ghbdtn\u{00a0}"
        }
        try check(observation?.confirms(read:{ requests.append($0); return "привет " }) == true)
        try check(requests.count == 2 && requests.allSatisfy { $0.location == start && $0.length == 7 })
        try check(TextEditReadback.slice("☕️ ghbdtn", CFRange(location:3,length:6)) == "ghbdtn")
        try check(TextEditReadback.slice("ab", CFRange(location:2,length:1)) == nil)
        try check(TextEditReadback.slice("ab", CFRange(location:Int.max,length:1)) == nil)
        try check(TextEditReadback(start:start,before:"test",after:"тест",read:{ _ in "next" }) == nil)
    }

    func testTerminalReplay() throws {
        // An isolated line discipline, with no shell or process attached.
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master,&slave,nil,nil,nil) == 0 else { throw CheckFailure(line:#line) }
        defer { close(master); close(slave) }
        var config = termios()
        try check(tcgetattr(slave,&config) == 0)
        config.c_lflag |= tcflag_t(ICANON)
        config.c_lflag &= ~tcflag_t(ECHO)
        config.c_iflag |= tcflag_t(IUTF8)
        withUnsafeMutableBytes(of:&config.c_cc) { $0[Int(VERASE)] = 127 }
        try check(tcsetattr(slave,TCSANOW,&config) == 0)
        try check(fcntl(slave,F_SETFL,O_NONBLOCK) == 0)
        for id in ["com.apple.Terminal", "com.mitchellh.ghostty", "com.googlecode.iterm2"] {
            let focus = Focus(pid:getpid(),element:nil,window:nil,appID:id)
            try check(focus.terminal)
            for (input,output,source) in [("ghbdtn","привет","com.apple.keylayout.Russian"),("привет","ghbdtn","com.apple.keylayout.ABC")] {
                try check(focus.replaceTail(input,with:output) == .replay)
                var bytes = Array(("prefix " + input).utf8)
                var keys = 0
                let access = TextAccess { event in
                    guard event.type == .keyDown else { return }
                    keys += 1
                    if event.getIntegerValueField(.keyboardEventKeycode) == 51 {
                        bytes.append(127)
                    } else {
                        var units = [UniChar](repeating:0,count:8), count = 0
                        event.keyboardGetUnicodeString(maxStringLength:8,actualStringLength:&count,unicodeString:&units)
                        bytes += String(utf16CodeUnits:units,count:count).utf8
                    }
                }
                access.erase(input.count)
                access.replay(output,layout:source)
                try check(keys == input.count + output.count)
                bytes.append(10)
                try check(write(master,bytes,bytes.count) == bytes.count)
                var poller = pollfd(fd:slave, events:Int16(POLLIN),revents:0)
                try check(poll(&poller,1,1000) == 1)
                var result = [UInt8](repeating:0,count:128)
                let size = read(slave,&result,128)
                try check(size > 0 && String(decoding:result.prefix(size),as:UTF8.self) == "prefix " + output + "\n")
            }
        }
        print("PASS: range-only verification and terminal replay through a UTF-8 PTY")
    }

    func testSystemLayouts() throws {
        let us = "com.apple.keylayout.US", pc = "com.apple.keylayout.RussianWin"
        let defaults = Preferences()
        var p = defaults
        p.reconcileLayouts([us, pc])
        try check(p.english == us && p.russian == pc)
        p.reconcileLayouts([us, pc, defaults.english, defaults.russian])
        try check(p.english == us && p.russian == pc)
        p.english = "custom"
        p.reconcileLayouts(["custom", defaults.english, defaults.russian])
        try check(p.english == "custom" && p.russian == defaults.russian)
        p.reconcileLayouts([])
        try check(p.english == "custom" && p.russian == defaults.russian)
        p.russian = "com.apple.keylayout.Russian-Phonetic"
        p.reconcileLayouts([us, pc, p.russian])
        try check(p.english == us && !p.canConvertLayout)

        let dir = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let file = dir.appendingPathComponent("settings.json")
        var saved = defaults
        saved.automatic = true
        saved.english = "missing"
        try JSONEncoder().encode(saved).write(to: file)
        let settings = Settings(folder: dir)
        try check(settings.value.automatic)
        settings.refreshLayouts([us, pc])
        settings.flush()
        let stored = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
        try check(stored.english == us && stored.russian == pc && stored.automatic)
    }

    func testIdleSettingsAndRetry() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        let settings = engine.settings
        let file = settings.folder.appendingPathComponent("settings.json")
        let manager = FileManager.default
        func inode() throws -> UInt64 {
            let attributes = try manager.attributesOfItem(atPath: file.path)
            guard let id = attributes[.systemFileNumber] as? UInt64 else { throw CheckFailure(line: #line) }
            return id
        }
        let original = try inode()
        engine.performMaintenance()
        let first = try inode()
        try check(first != original)
        for _ in 0..<4 { engine.performMaintenance() }
        let idle = try inode()
        try check(idle == first)

        // A maintenance tick can race the delayed save on the main queue.
        settings.value.automatic = false
        engine.performMaintenance()
        let edited = try inode()
        try check(edited != idle)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let delayed = try inode()
        try check(delayed == edited)
        let saved = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
        try check(!saved.automatic)

        // Block the atomic replacement until the delayed attempt has failed.
        try manager.removeItem(at: file)
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        settings.value.automatic = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        try manager.removeItem(at: file)
        engine.performMaintenance()
        let retried = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
        try check(retried.automatic)
        settings.value.automatic = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let debounced = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
        try check(!debounced.automatic)
        print("PASS: initial save, idle maintenance, debounce, retry")
    }

    func testPointerPassThroughDuringRecording() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        engine.beginShortcutRecording(0)
        let cases: [(CGMouseButton, CGEventType, CGEventType)] = [
            (.left, .leftMouseDragged, .leftMouseUp), (.right, .rightMouseDragged, .rightMouseUp),
            (.center, .otherMouseDragged, .otherMouseUp)
        ]
        for (button, drag, up) in cases {
            for type in [drag, up] {
                guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero,
                                          mouseButton: button) else { throw CheckFailure(line: #line) }
                try check(engine.handle(type, event) === event)
                try check(engine.settings.recording == 0)
                guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
                try check(engine.handle(type, event) == nil)
                try check(engine.endInputOperation(operation))
                guard let tag = engine.prepareReplay() else { throw CheckFailure(line: #line) }
                try check(replay(tag, in: engine)?.type == type)
                try check(engine.deferredEvents.isEmpty && engine.settings.recording == 0)
            }
        }
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
                                 mouseButton: .left) else { throw CheckFailure(line: #line) }
        try check(engine.handle(.leftMouseDown, down) === down && engine.settings.recording == nil)
        print("PASS: recording passes mouse drag and release, preserves replay, cancels on click")
    }

    func testModernTerms() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        engine.settings.value.english = "com.apple.keylayout.ABC"
        for layout in ["com.apple.keylayout.Russian", "com.apple.keylayout.RussianWin"] {
            engine.settings.value.russian = layout
            for (typed, expected) in [("ддь", "llm"), ("ДДЬ", "LLM"), ("Ддь", "Llm"),
                                      ("ддьы", "llms"), ("kkv", "ллм"), ("KKV", "ЛЛМ"),
                                      ("kkvrb", "ллмки"), ("мзт", "vpn"), ("dgy", "впн")] {
                engine.ownerSource = typed.first!.isASCII ? engine.settings.value.english : layout
                try check(engine.shouldAutomaticallyConvert(typed, completed: true))
                try check(engine.convert(typed) == expected)
            }
            let pc = layout.hasSuffix("Win")
            engine.ownerSource = engine.settings.value.english
            for expected in ["ещё", "её", "идёт", "счёт", "сжёг", "шьёт"] {
                let input = LayoutConversion.convert(expected, toRussian: false, pc: pc)
                try check(engine.shouldAutomaticallyConvert(input, completed: true))
                try check(engine.convert(input) == expected)
            }
            for term in ["шьёт", "сжёг", "llm", "LLMs", "ллм", "ЛЛМ", "ллмка", "гпт", "чатгпт", "JSON",
                         "впн", "тг", "nu", "кмк", "пж", "фпс", "чзх", "лмао", "rofl", "lmao", "см", "cv"] {
                engine.ownerSource = term.first!.isASCII ? engine.settings.value.english : layout
                for length in 1...term.count {
                    try check(!engine.shouldAutomaticallyConvert(String(term.prefix(length)), completed: false))
                }
                try check(!engine.shouldAutomaticallyConvert(term, completed: true))
            }
        }
        engine.ownerSource = engine.settings.value.english
        engine.settings.value.rules = [UserRule(text: "kkv"), UserRule(text: "llm", switches: true)]
        try check(!engine.shouldAutomaticallyConvert("kkv", completed: true))
        try check(engine.shouldAutomaticallyConvert("llm", completed: true))
    }

    func testBoundaryDecisions() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        engine.settings.value.english = "com.apple.keylayout.ABC"
        engine.settings.value.russian = "com.apple.keylayout.Russian"
        engine.ownerSource = engine.settings.value.english
        func result(_ input: String) -> String? {
            engine.boundaryCandidate(input, boundary: "space", source: engine.ownerSource).map {
                engine.convert($0.word) + $0.suffix
            }
        }
        try check(result("hello,") == nil && result("llm!") == nil)
        try check(result("ghbdtn,") == "привет," && result("ghbdtn...") == "привет...")
        try check(result("pyf.") == "знаю" && result("pyf.,") == "знаю,")
        try check(result("kkv?!") == "ллм?!")

        // The next boundary must see new rules, including a literal comma.
        engine.settings.value.rules = [UserRule(text: "ghbdtn,")]
        try check(result("ghbdtn,") == nil)
        engine.settings.value.rules[0].switches = true
        try check(result("ghbdtn,") == "приветб")
        let focus = Focus(pid: getpid(), element: nil, window: nil, appID: "test.fixture")
        engine.undo = ("before", "after", "", focus, engine.ownerSource, true, nil)
        try check(result("ghbdtn,") == nil)
        engine.undo = nil
        engine.settings.value.rules = []
        engine.ownerSource = engine.settings.value.russian
        try check(result("руддщ,") == "hello,")
        // Both directions match the dictionary. The destination veto still wins.
        let ambiguous = "ашн!"
        try check(engine.rules.decision(for: engine.normalize(ambiguous), completed: true, userRules: []) == .dictionaryAllows)
        try check(engine.rules.shouldConvert(engine.convert(ambiguous), completed: true, userRules: []))
        try check(result(ambiguous) == nil)
    }

    func testOneAutomaticSwitchPerWord() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        let focus = Focus(pid: getpid(), element: nil, window: nil, appID: "test.fixture")
        engine.settings.value.english = "com.apple.keylayout.US"
        engine.settings.value.russian = "com.apple.keylayout.RussianWin"
        let en = engine.settings.value.english
        engine.ownerSource = en
        try check(engine.shouldAutomaticallyConvert("cdth", completed: false))
        let prefix = engine.convert("cdth")
        try check(prefix == "свер")
        engine.ownerSource = engine.settings.value.russian
        engine.undo = ("cdth", prefix, "", focus, en, true, nil)
        for letter in "хщедрою" { engine.extendUndo(with: String(letter)) }
        try check(engine.undo?.after == "сверхщедрою")
        try check(engine.undo?.before == "cdth[otlhj.")
        try check(!engine.shouldAutomaticallyConvert("сверхщедрою", completed: true))
        engine.settings.value.rules = [UserRule(text:"^.{3,}$", mode:.regex, switches:true)]
        try check(!engine.shouldAutomaticallyConvert("сверхщедрою", completed:false))
        engine.undo!.suffix = " "
        engine.extendUndo(with:"р")
        try check(engine.shouldAutomaticallyConvert("рудд", completed:false))
        print("PASS: early correction survives continuation and boundary, next word can switch")
    }

    private let word = "ghbdtn"

    func testEarlyCorrectionKeepsPunctuationInUndo() throws {
        let engine = try makeEngine(learning: true, showPrompt: false)
        let focus = Focus(pid: ProcessInfo.processInfo.processIdentifier, element: nil, window: nil, appID: "test.fixture")
        for russian in ["com.apple.keylayout.Russian", "com.apple.keylayout.RussianWin"] {
            engine.settings.value.russian = russian
            for toRussian in [true, false] {
                let source = toRussian ? engine.settings.value.english : russian
                engine.ownerSource = source
                engine.undo = (toRussian ? "ghb" : "рудд", toRussian ? "при" : "hell", "", focus, source, true, nil)
                for character in (toRussian ? "вет,..." : "o,...") {
                    engine.extendUndo(with: String(character))
                }
                try check(engine.undo?.before == (toRussian ? "ghbdtn,..." : "руддщ,..."))
                try check(engine.undo?.after == (toRussian ? "привет,..." : "hello,..."))
                try check(engine.undo?.learningWord == (toRussian ? "ghbdtn" : "руддщ"))
                engine.registerCancellation(engine.undo!.learningWord!)
                try check(engine.settings.value.learningCounts[engine.undo!.before] == nil)
                // Input following a delivered boundary must invalidate the previous edit.
                engine.undo!.suffix = " "
                engine.extendUndo(with: "x")
                try check(engine.undo == nil)
            }
        }
    }

    func testModifierChordFiresOnlyOnFinalRelease() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        let modifiers = Shortcut.command | Shortcut.option | Shortcut.shift
        // Observe command dispatch through a setting in the fixture instead of editing a real field.
        engine.settings.value.shortcuts[1] = Shortcut()
        engine.settings.value.shortcuts[0] = Shortcut(modifiers: modifiers)
        guard let events = ConversionChord.events(source: nil), let release = events.last else {
            throw CheckFailure(line: #line)
        }

        for event in events.dropLast() {
            _ = engine.handle(event.type, event)
            try check(engine.settings.value.automatic)
        }
        _ = engine.handle(release.type, release)
        try check(!engine.settings.value.automatic)
        _ = engine.handle(release.type, release)
        try check(!engine.settings.value.automatic)
    }

    func testShortcutTapRecordingAndExecution() throws {
        let dir = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let settings = Settings(folder:dir)
        settings.value = Preferences()
        settings.value.automatic = true
        var sameFocus = true
        let engine = KeyboardEngine(settings:settings,resources:resources,currentModifierFlags:{ [] },captureTapFocus:{ { sameFocus } })
        defer { engine.stop() }
        let appID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        settings.setAppMode(.manual,for:appID)
        var timestamp: UInt64 = 10_000_000
        func event(_ key: UInt16,_ down: Bool,_ flags: UInt64,_ modifier: Bool) throws -> CGEvent {
            guard let event = CGEvent(keyboardEventSource:nil,virtualKey:key,keyDown:down) else { throw CheckFailure(line:#line) }
            event.type = modifier ? .flagsChanged : (down ? .keyDown : .keyUp)
            event.flags = CGEventFlags(rawValue:flags); timestamp += 40_000_000; event.timestamp=timestamp
            return event
        }
        func modifier(_ key:UInt16,_ flag:UInt64,_ device:UInt64) throws {
            for down in [true,false] { let e=try event(key,down,down ? flag|device : 0,true); try check(engine.handle(.flagsChanged,e) === e) }
        }
        func regular(_ key:UInt16,_ flags:UInt64) throws {
            for down in [true,false] { let e=try event(key,down,flags,false); try check(engine.handle(e.type,e) == nil) }
        }
        engine.beginShortcutRecording(0)
        try modifier(56,Shortcut.shift,2)
        try check(settings.recording == 0 && settings.recordingPreview?.contains("Левый") == true)
        try modifier(56,Shortcut.shift,2)
        let leftDouble=Shortcut(key:56,modifiers:Shortcut.shift,taps:2)
        try check(settings.recording == nil && settings.value.shortcuts[0] == leftDouble)
        try modifier(56,Shortcut.shift,2); try check(settings.value.automatic)
        try modifier(56,Shortcut.shift,2); try check(!settings.value.automatic)
        try modifier(60,Shortcut.shift,4); try modifier(60,Shortcut.shift,4); try check(!settings.value.automatic)
        try modifier(56,Shortcut.shift,2); sameFocus=false; try modifier(56,Shortcut.shift,2); try check(!settings.value.automatic); sameFocus=true
        engine.beginShortcutRecording(0)
        try modifier(60,Shortcut.shift,4)
        try check(settings.recordingPreview?.contains("Правый") == true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.8))
        try check(settings.value.shortcuts[0] == Shortcut(key:60,modifiers:Shortcut.shift,taps:1))
        try modifier(56,Shortcut.shift,2); try check(!settings.value.automatic)
        try modifier(60,Shortcut.shift,4); try check(settings.value.automatic)
        engine.beginShortcutRecording(0)
        try modifier(61,Shortcut.option,0x40); try modifier(61,Shortcut.option,0x40)
        try check(settings.value.shortcuts[0] == Shortcut(key:61,modifiers:Shortcut.option,taps:2))
        try modifier(61,Shortcut.option,0x40); try check(settings.value.automatic)
        try modifier(61,Shortcut.option,0x40); try check(!settings.value.automatic)
        engine.beginShortcutRecording(0)
        try regular(96,0); try regular(96,0)
        try check(settings.value.shortcuts[0] == Shortcut(key:96,taps:2))
        try regular(96,0); try check(!settings.value.automatic)
        try modifier(56,Shortcut.shift,2)
        try regular(96,0); try check(!settings.value.automatic)
        try regular(96,0); try check(settings.value.automatic)
        engine.beginShortcutRecording(0)
        try regular(47,Shortcut.command); try regular(47,Shortcut.command)
        try check(settings.value.shortcuts[0] == Shortcut(key:47,modifiers:Shortcut.command,taps:2))
        try regular(47,Shortcut.command); try check(settings.value.automatic)
        try regular(47,Shortcut.command); try check(!settings.value.automatic)
        settings.flush()
        try check(Settings(folder:dir).value.shortcuts[0] == settings.value.shortcuts[0])
        engine.beginShortcutRecording(1)
        try regular(47,Shortcut.command); try regular(47,Shortcut.command)
        try check(settings.value.shortcuts[1] != settings.value.shortcuts[0] && settings.recording == nil)
        engine.beginShortcutRecording(0)
        try modifier(56,Shortcut.shift,2)
        engine.cancelShortcutRecording()
        RunLoop.main.run(until:Date().addingTimeInterval(0.8))
        try check(settings.value.shortcuts[0] == Shortcut(key:47,modifiers:Shortcut.command,taps:2))
        // Changing focus, Secure Input and event-tap recovery invalidate a partial gesture.
        settings.value.shortcuts[0] = leftDouble
        try modifier(56,Shortcut.shift,2)
        guard let gap = CGEvent(source:nil) else { throw CheckFailure(line:#line) }
        _ = engine.handle(.tapDisabledByTimeout,gap)
        try modifier(56,Shortcut.shift,2); try check(!settings.value.automatic)
        engine.reset()
        try modifier(56,Shortcut.shift,2); secureInputEnabled=true
        try modifier(56,Shortcut.shift,2); secureInputEnabled=false
        try check(!settings.value.automatic)
        let rightDouble=Shortcut(key:60,modifiers:Shortcut.shift,taps:2)
        settings.value.shortcuts[0] = leftDouble
        settings.value.shortcuts[1] = rightDouble
        engine.reset()
        try modifier(60,Shortcut.shift,4); try modifier(56,Shortcut.shift,2)
        try check(!engine.busy && !settings.value.automatic)
        try modifier(60,Shortcut.shift,4); try check(!engine.busy)
        try modifier(60,Shortcut.shift,4); try check(engine.busy && !settings.value.automatic)
        engine.stop() // cancel the scheduled correction without touching any field
        try modifier(56,Shortcut.shift,2); try modifier(56,Shortcut.shift,2)
        try check(settings.value.automatic && !engine.busy)
        print("PASS: one recorder, left/right modifier taps, other keys and chords, single delay, double execution, persistence, conflicts, recovery")
    }

    func testTapInterruptionDiscardsIncompleteShortcut() throws {
        guard let events = ConversionChord.events(source: nil),
              let press = events.first else {
            throw CheckFailure(line: #line)
        }
        let shortGesture = Array(events.prefix(2)) + events.suffix(2)
        var held: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift]
        let engine = try makeEngine(learning: false, showPrompt: false, currentModifierFlags: { held })
        engine.settings.value.shortcuts[1] = Shortcut()
        engine.settings.value.shortcuts[0] = Shortcut(modifiers: Shortcut.command | Shortcut.option)

        for interruption: CGEventType in [.tapDisabledByTimeout, .tapDisabledByUserInput] {
            engine.settings.value.automatic = true
            for event in events.prefix(3) { _ = engine.handle(event.type, event) }
            _ = engine.handle(interruption, press)
            for event in events.suffix(3) { _ = engine.handle(event.type, event) }
            try check(engine.settings.value.automatic)
            for event in shortGesture { _ = engine.handle(event.type, event) }
            try check(!engine.settings.value.automatic)
        }

        engine.settings.value.automatic = true
        for event in events.prefix(3) { _ = engine.handle(event.type, event) }
        engine.stop()
        for event in events.suffix(3) { _ = engine.handle(event.type, event) }
        try check(engine.settings.value.automatic)

        held = []
        _ = engine.handle(.tapDisabledByTimeout, press)
        for event in shortGesture { _ = engine.handle(event.type, event) }
        try check(!engine.settings.value.automatic)
    }

    func testObsoleteReplayDoesNotCompleteNewReplay() throws {
        guard let events = ConversionChord.events(source: nil), let release = events.last else {
            throw CheckFailure(line: #line)
        }
        let held: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift]
        let engine = try makeEngine(learning: false, showPrompt: false, currentModifierFlags: { held })
        engine.settings.value.shortcuts[0] = Shortcut(modifiers: Shortcut.command | Shortcut.option)
        guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        try check(engine.handle(release.type, release) == nil)
        try check(engine.handle(events[3].type, events[3]) == nil)
        try check(engine.endInputOperation(operation))
        guard let old = engine.prepareReplay() else { throw CheckFailure(line: #line) }
        _ = engine.handle(.tapDisabledByTimeout, release)
        guard let current = engine.prepareReplay() else { throw CheckFailure(line: #line) }
        try check(old != current)
        try check(replay(old, in: engine) == nil)
        try check(engine.pendingReplay == current)
        try check(replay(current, in: engine) != nil)
        try check(engine.pendingReplay == nil)
        guard let remaining = engine.prepareReplay() else { throw CheckFailure(line: #line) }
        try check(replay(remaining, in: engine) != nil)
        for event in events.suffix(3) { _ = engine.handle(event.type, event) }
        try check(engine.settings.value.automatic)
        for event in Array(events.prefix(2)) + events.suffix(2) { _ = engine.handle(event.type, event) }
        try check(!engine.settings.value.automatic)
    }

    func testSecureInputBypassesRecording() throws {
        guard let events = ConversionChord.events(source: nil), let press = events.first else {
            throw CheckFailure(line: #line)
        }
        let engine = try makeEngine(learning: false, showPrompt: false)
        let original = Shortcut(modifiers: Shortcut.control)
        engine.settings.value.shortcuts[0] = original
        engine.settings.value.shortcuts[1] = Shortcut()
        engine.settings.recording = 0
        _ = engine.handle(.flagsChanged, press)

        secureInputEnabled = true
        defer { secureInputEnabled = false }
        for event in events { try check(engine.handle(event.type, event) != nil) }
        try check(engine.settings.value.shortcuts[0] == original)
        try check(engine.settings.recording == 0)
        try check(engine.shortcutRecorder.changed(0) == nil)

        guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        press.setIntegerValueField(.eventSourceUserData, value: 42)
        for event in events { try check(engine.handle(event.type, event) == nil) }
        secureInputEnabled = false
        try check(engine.endInputOperation(operation))
        for originalEvent in events {
            guard let next = engine.prepareReplay() else { throw CheckFailure(line: #line) }
            try check(replay(next, in: engine)?.flags == originalEvent.flags)
        }
        try check(engine.deferredEvents.isEmpty)
        try check(engine.settings.value.shortcuts[0] == original)
        try check(engine.settings.recording == 0)

        for event in events { _ = engine.handle(event.type, event) }
        try check(engine.settings.value.shortcuts[0] == Shortcut(modifiers: Shortcut.command | Shortcut.option | Shortcut.shift))
        try check(engine.settings.recording == nil)
    }

    func testReplayKeepsQueueOrderWhenBusyAgain() throws {
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: .zero, mouseButton: .left) else {
            throw CheckFailure(line: #line)
        }
        let engine = try makeEngine(learning: false, showPrompt: false)
        guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        try check(engine.handle(down.type, down) == nil)
        try check(engine.handle(up.type, up) == nil)
        try check(engine.endInputOperation(operation))
        guard let first = engine.prepareReplay() else { throw CheckFailure(line: #line) }
        try check(engine.beginInputOperation() != nil)
        try check(replay(first, in: engine) == nil)
        try check(engine.deferredEvents.map { $0.event.type } == [.leftMouseDown, .leftMouseUp])
    }

    func testMissingReplayReleasesInput() throws {
        var posted: [CGEvent] = []
        let engine = try makeEngine(learning: false, showPrompt: false,
                                    access: TextAccess { posted.append($0) }, replayWait: .milliseconds(10),
                                    captureReplayDestination: { { false } })
        let key: UInt16 = 47
        guard let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let queued = ConversionChord.events(source: nil)?.first else { throw CheckFailure(line: #line) }
        down.flags = [.maskCommand]
        up.flags = [.maskCommand]
        engine.settings.value.shortcuts[0] = Shortcut(key: key, modifiers: Shortcut.command)
        try check(engine.handle(.keyDown, down) == nil)
        guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        try check(engine.handle(.keyUp, up) == nil)
        try check(engine.handle(queued.type, queued) == nil)
        try check(engine.endInputOperation(operation))
        engine.drainInput()
        try check(posted.count == 1 && engine.pendingReplay != nil)
        try waitForReplayToDrain(engine)
        try check(posted.count == 1)

        try check(engine.handle(.keyDown, down) == nil)
        try check(engine.suppressedKeys.contains(key))
        try check(engine.handle(posted[0].type, posted[0]) == nil)
        try check(engine.suppressedKeys.contains(key))
        try check(engine.handle(.keyUp, up) == nil)
        try check(engine.handle(.keyUp, up) != nil)
    }

    func testMissingReplayKeepsInputAtTheOriginalDestination() throws {
        var posted: [CGEvent] = []
        let engine = try makeEngine(learning: false, showPrompt: false,
                                    access: TextAccess { posted.append($0) }, replayWait: .milliseconds(10),
                                    captureReplayDestination: { { true } })
        guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        for key in [UInt16(0),11,8] {
            for down in [true,false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
                    throw CheckFailure(line: #line)
                }
                try check(engine.handle(event.type, event) == nil)
            }
        }
        try check(engine.endInputOperation(operation))
        engine.drainInput()
        try check(posted.map(\.type) == [.null])
        try waitForReplayToDrain(engine)
        try check(posted.dropFirst().map(\.type) == [.keyDown,.keyUp,.keyDown,.keyUp,.keyDown,.keyUp])
        try check(posted.dropFirst().map { $0.getIntegerValueField(.keyboardEventKeycode) } == [0,0,11,11,8,8])
        try check(engine.handle(.null, posted[0]) == nil)
    }

    func testStaleOperationCannotReleaseNewOperation() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        guard let original = engine.beginInputOperation(), let event = CGEvent(source: nil) else {
            throw CheckFailure(line: #line)
        }
        _ = engine.handle(.tapDisabledByTimeout, event)
        guard let current = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        try check(!engine.endInputOperation(original))
        try check(engine.busy)
        engine.appChanged()
        try check(engine.endInputOperation(current))
        try check(!engine.busy)
    }

    func testReplayDoesNotPostIntoSecureInput() throws {
        var posted = 0
        let engine = try makeEngine(learning: false, showPrompt: false,
                                    access: TextAccess { _ in posted += 1 })
        guard let event = ConversionChord.events(source: nil)?.first,
              let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
        try check(engine.handle(event.type, event) == nil)
        try check(engine.endInputOperation(operation))
        secureInputEnabled = true
        defer { secureInputEnabled = false }
        engine.drainInput()
        try check(posted == 0 && engine.pendingReplay == nil && engine.deferredEvents.isEmpty)
    }

    private func replay(_ tag: Int64, in engine: KeyboardEngine) -> CGEvent? {
        let event = TextAccess.controlEvent(tag)!
        return engine.handle(event.type, event)
    }

    private func waitForReplayToDrain(_ engine: KeyboardEngine) throws {
        let deadline = Date().addingTimeInterval(1)
        while engine.pendingReplay != nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        try check(engine.pendingReplay == nil && engine.deferredEvents.isEmpty)
    }

    func testEnabledLearningPersistsCountAndPreventsConversionAfterSecondCancellation() throws {
        let engine = try makeEngine(learning: true, showPrompt: true)
        try check(engine.shouldAutomaticallyConvert("ghb", completed: false))
        try check(engine.shouldAutomaticallyConvert(word, completed: true))

        engine.registerCancellation(word)
        try check(engine.settings.value.learningCounts[word] == 1)
        try check(engine.settings.value.rules.isEmpty)
        engine.settings.flush()

        let resumed = reload(engine)
        try check(resumed.settings.value.learningCounts[word] == 1)
        resumed.registerCancellation(word)
        try check(resumed.pendingLearningPrompt == nil)
        try check(resumed.settings.value.learningCounts[word] == nil)
        resumed.settings.flush()

        let learned = reload(resumed)
        guard let rule = learned.settings.value.rules.first else {
            throw CheckFailure(line: #line)
        }
        try check(learned.settings.value.rules.count == 1)
        try check(rule.text == word)
        try check(rule.mode == .exact)
        try check(rule.enabled)
        try check(rule.caseSensitive)
        try check(!rule.switches)
        try check(!learned.shouldAutomaticallyConvert("ghb", completed: false))
        try check(!learned.shouldAutomaticallyConvert(word, completed: true))
        try check(learned.shouldAutomaticallyConvert("rfr", completed: true))
    }

    func testLearningPromptDeliversOnceAndAcceptingItCreatesAnException() throws {
        let engine = try makeEngine(learning: false, showPrompt: true)
        var offeredWords: [String] = []
        engine.onLearning = { word in
            offeredWords.append(word)
        }

        engine.registerCancellation(word)
        try check(engine.pendingLearningPrompt == nil)
        engine.registerCancellation(word)
        try check(engine.pendingLearningPrompt == word)
        try check(engine.settings.value.rules.isEmpty)
        engine.drainInput()
        engine.drainInput()
        let delivered = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { delivered.signal() }
        let deadline = Date().addingTimeInterval(2)
        while delivered.wait(timeout: .now()) != .success {
            try check(Date() < deadline)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        try check(offeredWords == [word])

        engine.resolveLearningPrompt(for: word, accepted: true, suppressFuturePrompts: false)
        try check(engine.settings.value.learning)
        try check(engine.settings.value.learningCounts[word] == nil)
        try check(!engine.shouldAutomaticallyConvert(word, completed: true))
    }

    func testDecliningResetsCountAndSuppressionStopsFuturePrompts() throws {
        let engine = try makeEngine(learning: false, showPrompt: true)
        engine.registerCancellation(word)
        engine.registerCancellation(word)
        try check(engine.pendingLearningPrompt == word)
        engine.drainInput()

        engine.resolveLearningPrompt(for: word, accepted: false, suppressFuturePrompts: false)
        try check(engine.settings.value.learningCounts[word] == nil)
        try check(engine.settings.value.showLearningPrompt)
        engine.registerCancellation(word)
        try check(engine.pendingLearningPrompt == nil)
        engine.registerCancellation(word)
        try check(engine.pendingLearningPrompt == word)
        engine.drainInput()

        engine.resolveLearningPrompt(for: word, accepted: false, suppressFuturePrompts: true)
        engine.registerCancellation(word)
        engine.registerCancellation(word)
        try check(engine.pendingLearningPrompt == nil)
        try check(!engine.settings.value.learning)
        try check(!engine.settings.value.showLearningPrompt)
        try check(engine.settings.value.rules.isEmpty)
        try check(engine.shouldAutomaticallyConvert(word, completed: true))
    }

    func testRememberedManualCorrectionBecomesAnExactRule() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        let token = "qzqxq"
        let existing = UserRule(text: token, caseSensitive: true)
        engine.settings.value.rules = [UserRule(text: "qzq", mode: .prefix), existing]
        try check(!engine.shouldAutomaticallyConvert(token, completed: true))
        guard let rule = engine.manualLearningRule(before: token, after: engine.convert(token)) else {
            throw CheckFailure(line: #line)
        }
        try check(engine.manualLearningRule(before: "two words", after: "ецщ цщквы") == nil)
        try check(engine.manualLearningRule(before: "42", after: "42") == nil)
        engine.settings.saveExactRule(rule)
        engine.settings.flush()
        let reloaded = reload(engine)
        try check(reloaded.settings.value.rules.count == 2)
        try check(reloaded.settings.value.rules.first?.id == existing.id)
        try check(reloaded.shouldAutomaticallyConvert(token, completed: true))
        try check(!reloaded.shouldAutomaticallyConvert(token, completed: false))
        try check(!reloaded.shouldAutomaticallyConvert(token + "x", completed: true))
    }

    func testLearnedRussianSpellingKeepsMatchingAfterReload() throws {
        let engine = try makeEngine(learning: true, showPrompt: false)
        engine.ownerSource = engine.settings.value.russian
        let typed = "руддщё"
        let dictionarySpelling = engine.normalize(typed)
        try check(dictionarySpelling != typed)
        try check(engine.shouldAutomaticallyConvert(typed, completed: true))
        engine.registerCancellation(typed)
        engine.registerCancellation(typed)
        engine.settings.flush()

        let reloaded = reload(engine)
        reloaded.ownerSource = reloaded.settings.value.russian
        try check(reloaded.settings.value.rules.first?.text == typed)
        try check(!reloaded.shouldAutomaticallyConvert(typed, completed: true))
        try check(!reloaded.shouldAutomaticallyConvert("рудд", completed: false))

        // Existing rules entered in either spelling keep working.
        reloaded.settings.value.rules = [UserRule(text: dictionarySpelling, caseSensitive: true)]
        try check(!reloaded.shouldAutomaticallyConvert(typed, completed: true))
    }

    func testReadbackDistinguishesDeliveryFromEditorChange() throws {
        let offset = "🙂 ".utf16.count
        let readback = TextEditReadback(value: "🙂 што\u{00a0}", start: offset, before: "што ", after: "inj ")
        try check(readback != nil)
        try check(readback?.confirms("🙂 што ") == false)
        try check(readback?.confirms("🙂 што inj ") == false)
        try check(readback?.confirms("🙂 inj следующий текст") == true)
        try check(TextEditReadback(value: "🙂 unrelated", start: offset, before: "што ", after: "inj ") == nil)
    }

    func testConversionDiagnosticsAreOptInAndExportInOrder() throws {
        let engine = try makeEngine(learning: false, showPrompt: false)
        let diagnostics = engine.conversionDiagnostics
        let privateToken = "privateWordFixture"
        diagnostics.record(.keyboard, "beforeOptIn")
        try check(!diagnostics.hasSession)
        diagnostics.start()
        _ = engine.shouldAutomaticallyConvert(privateToken, completed: true, boundary: "space")
        secureInputEnabled = true
        _ = engine.shouldAutomaticallyConvert(privateToken, completed: true, boundary: "space")
        secureInputEnabled = false
        diagnostics.stop()
        diagnostics.record(.keyboard, "afterStop")
        let report = try engine.conversionReport(example: "test → тест")
        let json = try JSONSerialization.jsonObject(with: report) as? [String: Any]
        let events = json?["events"] as? [[String: Any]] ?? []
        try check(json?["schemaVersion"] as? Int == 1)
        try check(json?["userProvidedExample"] as? String == "test → тест")
        try check(events.contains { $0["reason"] as? String == "secureInput" && $0["context"] == nil && $0["wordLength"] == nil })
        let encoded = String(decoding: report, as: UTF8.self)
        try check(!encoded.contains(privateToken))
        try check(!encoded.contains("beforeOptIn"))
        try check(!encoded.contains("afterStop"))

        diagnostics.start()
        for index in 0..<410 { diagnostics.record(.keyboard, "event\(index)") }
        diagnostics.record(.keyboard, "secureInput")
        diagnostics.record(.keyboard, "secureInput")
        let wrapped = try engine.conversionReport(example: "")
        let wrappedJSON = try JSONSerialization.jsonObject(with: wrapped) as? [String: Any]
        let wrappedEvents = wrappedJSON?["events"] as? [[String: Any]] ?? []
        try check(wrappedJSON?["overwrittenEvents"] as? Int == 11)
        try check(wrappedJSON?["userProvidedExample"] == nil)
        try check(wrappedEvents.count == 400)
        try check(wrappedEvents.first?["reason"] as? String == "event11")
        try check(wrappedEvents.last?["reason"] as? String == "secureInput")
    }

    private func makeEngine(learning: Bool, showPrompt: Bool,
                            currentModifierFlags: @escaping () -> CGEventFlags = { [] },
                            access: TextAccess = TextAccess(), replayWait: DispatchTimeInterval = .milliseconds(250),
                            captureReplayDestination: @escaping () -> (() -> Bool) = { { false } }) throws -> KeyboardEngine {
        let folder = self.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        var preferences = Preferences()
        preferences.automatic = true
        preferences.learning = learning
        preferences.showLearningPrompt = showPrompt
        try JSONEncoder().encode(preferences).write(to: folder.appendingPathComponent("settings.json"))
        return makeEngine(folder: folder, currentModifierFlags: currentModifierFlags, access: access, replayWait: replayWait,
                          captureReplayDestination: captureReplayDestination)
    }

    private func reload(_ engine: KeyboardEngine) -> KeyboardEngine {
        makeEngine(folder: engine.settings.folder)
    }

    private func makeEngine(folder: URL, currentModifierFlags: @escaping () -> CGEventFlags = { [] },
                            access: TextAccess = TextAccess(), replayWait: DispatchTimeInterval = .milliseconds(250),
                            captureReplayDestination: @escaping () -> (() -> Bool) = { { false } }) -> KeyboardEngine {
        let engine = KeyboardEngine(settings: Settings(folder: folder), resources: resources,
                                    currentModifierFlags: currentModifierFlags, access: access, replayWait: replayWait,
                                    captureReplayDestination: captureReplayDestination)
        engine.ownerSource = engine.settings.value.english
        return engine
    }
}

private struct CheckFailure: Error, CustomStringConvertible {
    let line: UInt
    var description: String { "Self-learning check failed at SelfLearningChecks.swift:\(line)" }
}

private func check(_ condition: @autoclosure () -> Bool, line: UInt = #line) throws {
    guard condition() else { throw CheckFailure(line: line) }
}

// Run separately so previous fixtures and their pending timers cannot affect memory samples.
private extension SelfLearningChecks {
    func testInputSoak() throws {
        let engine = try makeEngine(learning: false, showPrompt: false,
                                    access: TextAccess { _ in preconditionFailure("Unexpected event post") },
                                    captureReplayDestination: { { true } })
        let settings = engine.settings
        let file = settings.folder.appendingPathComponent("settings.json")
        let manager = FileManager.default
        let buttons: [(CGMouseButton, CGEventType, CGEventType, CGEventType)] = [
            (.left, .leftMouseDown, .leftMouseDragged, .leftMouseUp),
            (.right, .rightMouseDown, .rightMouseDragged, .rightMouseUp),
            (.center, .otherMouseDown, .otherMouseDragged, .otherMouseUp)
        ]
        let started = ProcessInfo.processInfo.systemUptime
        var direct = 0, queued = 0, samples = [UInt64]()
        engine.performMaintenance()
        for round in 1...240 {
            try autoreleasepool {
                for (button, down, drag, up) in buttons {
                    let events = try [drag, up, down, drag, up].enumerated().map { index, type in
                        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                                  mouseCursorPosition: CGPoint(x: index, y: round),
                                                  mouseButton: button) else { throw CheckFailure(line: #line) }
                        return event
                    }
                    engine.beginShortcutRecording(0)
                    for _ in 0..<1000 {
                        for event in events.prefix(2) {
                            try check(engine.handle(event.type, event) === event)
                            direct += 1
                        }
                    }
                    try check(settings.recording == 0)
                    guard let operation = engine.beginInputOperation() else { throw CheckFailure(line: #line) }
                    for event in events { try check(engine.handle(event.type, event) == nil) }
                    try check(engine.endInputOperation(operation))
                    for (index, event) in events.enumerated() {
                        guard let tag = engine.prepareReplay(), let result = replay(tag, in: engine) else {
                            throw CheckFailure(line: #line)
                        }
                        try check(result.type == event.type && result.location == event.location)
                        try check(result.getIntegerValueField(.mouseEventButtonNumber) == event.getIntegerValueField(.mouseEventButtonNumber))
                        try check(settings.recording == (index < 2 ? 0 : nil))
                        queued += 1
                    }
                    try check(engine.deferredEvents.isEmpty && engine.pendingReplay == nil)
                }

                // Coalesce a burst, then exercise the timer, debounce, retry and explicit flush.
                settings.value.automatic.toggle()
                settings.value.learningCounts["fixture"] = round
                settings.setAppMode(round.isMultiple(of: 2) ? .manual : .disabled, for: "test.fixture")
                switch round % 4 {
                case 0: engine.performMaintenance()
                case 1: break
                case 2:
                    try manager.removeItem(at: file)
                    try manager.createDirectory(at: file, withIntermediateDirectories: false)
                    engine.performMaintenance()
                    try manager.removeItem(at: file)
                    engine.performMaintenance()
                default: settings.flush()
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let saved = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
                try check(saved.automatic == settings.value.automatic && saved.learningCounts["fixture"] == round)
                try check(saved.appProfiles == settings.value.appProfiles)
                let before = try manager.attributesOfItem(atPath: file.path)[.systemFileNumber] as? UInt64
                for _ in 0..<60 { engine.performMaintenance() }
                let after = try manager.attributesOfItem(atPath: file.path)[.systemFileNumber] as? UInt64
                try check(before != nil && before == after)
            }
            if round.isMultiple(of: 10) {
                var info = rusage_info_v2()
                let result = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                        proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
                    }
                }
                try check(result == 0 && info.ri_phys_footprint > 0)
                samples.append(info.ri_phys_footprint)
                print("round=\(round) footprint=\(info.ri_phys_footprint) rss=\(info.ri_resident_size)")
                fflush(stdout)
            }
        }
        let reloaded = Settings(folder: settings.folder)
        try check(reloaded.value.learningCounts["fixture"] == 240)
        try check(reloaded.value.appProfiles == settings.value.appProfiles)
        // Skip warm-up. Compare medians across 5 samples to tolerate allocator noise.
        let early = samples.dropFirst(4).prefix(5).sorted()[2]
        let late = samples.suffix(5).sorted()[2]
        print("footprint early=\(early) late=\(late) bytes")
        try check(late <= early + 2 * 1024 * 1024)
        print("PASS: \(direct) direct, \(queued) replayed, 240 saves, 60 retries, 14400 idle checks in \(ProcessInfo.processInfo.systemUptime - started)s")
    }
}
