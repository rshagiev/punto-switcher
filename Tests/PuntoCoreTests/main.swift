import Foundation
import PuntoCore
final class CoreTests {
    func testRussianKeyboardAndPunctuation() {
        XCTAssertEqual(LayoutConversion.english.count,LayoutConversion.russian.count)
        XCTAssertEqual(LayoutConversion.english.count,LayoutConversion.russianPC.count)
        for (input,output) in [("ghbdtn","привет"),("Ghbdtn","Привет"),("privet","зкшмуе"),("djj,ot","вообще"),("[etdj","хуево"),("ghbdtn;","приветж")] {
            XCTAssertEqual(LayoutConversion.convert(input,toRussian:true),output)
            XCTAssertEqual(LayoutConversion.convert(output,toRussian:false),input)
        }
    }
    func testBundledEndings() {
        let root = URL(fileURLWithPath:"Resources")
        let index = TrailingPunctuation.Endings(resources:root)
        let words = try! String(contentsOf:root.appendingPathComponent("endings.dat.txt"),encoding:.utf8)
            .split(separator:"\n")
        XCTAssertFalse(words.isEmpty)
        // The generator and the mapped index must agree on byte ordering.
        XCTAssertTrue(zip(words, words.dropFirst()).allSatisfy { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        XCTAssertTrue(words.allSatisfy { index.contains(String($0)) })
        XCTAssertTrue(index.contains("ПОМОЩЬЮ"))
        XCTAssertFalse(index.contains(""))
        XCTAssertFalse(index.contains("яяяяя"))
        XCTAssertFalse(index.contains("абажурн"))
        XCTAssertTrue(TrailingPunctuation.Endings(resources:root.appendingPathComponent("missing")).contains("word"))
    }
    func testTrailingPunctuation() {
        for (input, word, suffix) in [
            ("ghbdtn,", "ghbdtn", ","), ("ghbdtn.", "ghbdtn", "."),
            ("ghbdtn...", "ghbdtn", "..."), ("k.,jdm", "k.,jdm", ""),
            ("hf,jnf", "hf,jnf", ""), ("руддщ,", "руддщ", ","),
            ("бюро", "бюро", ""), (",", "", ","), ("", "", "")
        ] {
            let result = TrailingPunctuation.split(input)
            XCTAssertEqual(result.word, word)
            XCTAssertEqual(result.suffix, suffix)
        }
    }

    func testPunctuationUserRulePriority() {
        let rules = AutoRules(dictionary: "_B ghb")
        func candidate(_ text: String, _ userRules: [UserRule]) -> String? {
            let result = TrailingPunctuation.conversionCandidate(text, decision: {
                rules.decision(for: $0, completed: true, userRules: userRules)
            }, shouldConvert: { rules.shouldConvert($0, completed: true, userRules: userRules) })
            return result.map { LayoutConversion.convert($0.word, toRussian: true) + $0.suffix }
        }
        XCTAssertEqual(candidate("ghbdtn,", []), "привет,")
        for mode: UserRule.Mode in [.exact, .prefix, .contains, .regex] {
            XCTAssertNil(candidate("ghbdtn,", [UserRule(text: "ghbdtn,", mode: mode)]))
        }
        XCTAssertEqual(candidate("pk.,", [UserRule(text: "pk.,", switches: true)]), "злюб")
        XCTAssertEqual(candidate("ghbdtn,", [UserRule(text: "ghbdtn,", switches: true)]), "приветб")
        XCTAssertNil(candidate("ghbdtn,", [UserRule(text: "ghbdtn")]))
        XCTAssertNil(candidate(",", []))
    }

    func testEarlyCorrectionPunctuationUndo() {
        for pc in [false, true] {
            for toRussian in [false, true] {
                let before = toRussian ? "ghb" : "рудд"
                let after = LayoutConversion.convert(before, toRussian: toRussian, pc: pc)
                let continuation = toRussian ? "вет,..." : "o,..."
                let restored = before + TrailingPunctuation.originalContinuation(continuation) {
                    LayoutConversion.convert($0, toRussian: !toRussian, pc: pc)
                }
                let displayed = after + continuation
                XCTAssertTrue(restored.hasSuffix(",..."))
                let learningWord = String(restored.dropLast(TrailingPunctuation.split(displayed).suffix.count))
                XCTAssertEqual(learningWord, toRussian ? "ghbdtn" : "руддщ")
            }
        }
    }

    func testBundledPunctuationCandidates(_ rules: AutoRules) {
        let endings = TrailingPunctuation.Endings(resources: URL(fileURLWithPath: "Resources"))
        for pc in [false, true] {
            for toRussian in [false, true] {
                func normalize(_ word: String, russian: Bool) -> String {
                    guard russian && !pc else { return word }
                    let map = Dictionary(uniqueKeysWithValues: zip(Array(LayoutConversion.russian), Array(LayoutConversion.russianPC)))
                    return String(word.map { map[$0] ?? $0 })
                }
                func decision(_ word: String) -> AutoRules.Decision {
                    rules.decision(for: normalize(word, russian: !toRussian), completed: true, userRules: [], typedWord: word, pc: pc)
                }
                func accepts(_ word: String) -> Bool {
                    let d = decision(word)
                    guard d.converts else { return false }
                    let converted = LayoutConversion.convert(word, toRussian: toRussian, pc: pc)
                    return d != .dictionaryAllows || !rules.shouldConvert(normalize(converted, russian: toRussian), completed: true, userRules: [])
                }
                let cases = toRussian ? [
                    ("kkv?!", "ллм?!"), ("llm!", "llm!"), ("JWT:", "JWT:"),
                    (LayoutConversion.convert("ещё", toRussian: false, pc: pc) + "!", "ещё!"),
                    ("llm,", "llm,"), ("JSON.", "JSON."), ("kkv...", "ллм..."),
                    ("ghbdtn,", "привет,"), ("ghbdtn.", "привет."), ("ghbdtn...", "привет..."),
                    ("pyf.", "знаю"), ("Pyf.,", "Знаю,"), ("pyf....", "знаю..."),
                    ("ltkf.", "делаю"), ("[kt,", "хлеб"), ("[kt,.", "хлеб."),
                    ("regk.", "куплю"), ("xbnf.", "читаю"), ("ctvm.", "семью"),
                    ("ntcn,", "тест,"), ("crf;e,", "скажу,"), ("k.,jdm", "любовь"), ("hf,jnf", "работа"), (".uj", "юго"),
                    ("hello,", "hello,"), ("hello.", "hello."), ("3.14", "3.14"), ("example.com", "example.com")
                ] : [
                    ("ллм?", "ллм?"), ("тг!", "тг!"), ("пж)", "пж)"), ("ддь?!", "llm?!"),
                    ("шьёт", "шьёт"), ("сжёг.", "сжёг."), ("ддь,", "llm,"), ("ДДЬ.", "LLM."), ("ллм...", "ллм..."),
                    ("руддщ,", "hello,"), ("руддщ.", "hello."), ("привет,", "привет,"),
                    ("любовь.", "любовь."), ("бюро", "бюро")
                ]
                for (input, expected) in cases {
                    let candidate = TrailingPunctuation.conversionCandidate(input, isRussianWord: {
                        toRussian && endings.contains(LayoutConversion.convert($0, toRussian: true, pc: pc))
                    }, decision: decision, shouldConvert: accepts)
                    let actual = candidate.map { LayoutConversion.convert($0.word, toRussian: toRussian, pc: pc) + $0.suffix } ?? input
                    XCTAssertEqual(actual, expected)
                }
            }
        }
    }

    func testSelectionKeepsWhitespaceAndEmoji() {
        XCTAssertEqual(LayoutConversion.selection("ghbdtn\tруддщ\n🙂"),"привет\thello\n🙂")
        XCTAssertEqual(LayoutConversion.selection("  Ghbdtn  "),"  Привет  ")
        XCTAssertEqual(LayoutConversion.selection(""),"")
    }
    func testCaseToggle() {
        XCTAssertEqual(LayoutConversion.changeCase("Привет Hello"),"ПРИВЕТ HELLO")
        XCTAssertEqual(LayoutConversion.changeCase("ПРИВЕТ HELLO"),"привет hello")
    }
    func testChordAfterOrdinaryTyping() {
        var c = ChordTracker(); c.keyPressed()
        XCTAssertNil(c.changed(Shortcut.command))
        XCTAssertNil(c.changed(Shortcut.command|Shortcut.option|Shortcut.shift))
        XCTAssertNil(c.changed(Shortcut.shift))
        XCTAssertEqual(c.changed(0),Shortcut.command|Shortcut.option|Shortcut.shift)
        XCTAssertNil(c.changed(0))
    }
    func testChordDoesNotFireAfterModifiedKey() {
        var c = ChordTracker(); _ = c.changed(Shortcut.command|Shortcut.option|Shortcut.shift); c.keyPressed()
        XCTAssertNil(c.changed(0))
    }
    func testPhysicalTapSequences() {
        let modifiers = PhysicalModifier.allCases
        var stream = KeyTapSequence()
        for modifier in modifiers {
            let single = modifier.stroke
            var double = single; double.taps = 2
            stream.press(single,at:0)
            XCTAssertEqual(stream.release(key:modifier.rawValue,at:50_000_000),single)
            stream.press(single,at:100_000_000)
            XCTAssertEqual(stream.release(key:modifier.rawValue,at:150_000_000),double)
            XCTAssertNil(stream.release(key:modifier.rawValue,at:160_000_000))
            XCTAssertTrue(single.conflicts(with:double))
            XCTAssertTrue(single.conflicts(with:Shortcut(modifiers:modifier.flag)))
            for other in modifiers where other != modifier { XCTAssertFalse(single.conflicts(with:other.stroke)) }
            XCTAssertEqual(try! JSONDecoder().decode(Shortcut.self,from:JSONEncoder().encode(double)),double)
        }
        let left = PhysicalModifier.leftShift.stroke, right = PhysicalModifier.rightShift.stroke
        stream.press(left,at:0); XCTAssertEqual(stream.release(key:56,at:50_000_000),left)
        stream.press(right,at:100_000_000); XCTAssertEqual(stream.release(key:60,at:150_000_000),right)
        stream.press(right,at:1_000_000_000); XCTAssertEqual(stream.release(key:60,at:1_050_000_000),right)
        stream.press(right,at:1_100_000_000); stream.reset(); XCTAssertNil(stream.release(key:60,at:1_150_000_000))
        stream.press(left,at:0); XCTAssertNil(stream.release(key:56,at:600_000_000))
        let key = Shortcut(key:47,modifiers:Shortcut.command)
        stream.press(key,at:0); XCTAssertEqual(stream.release(key:47,at:50_000_000),key)
        stream.press(key,at:100_000_000); XCTAssertEqual(stream.release(key:47,at:150_000_000),Shortcut(key:47,modifiers:Shortcut.command,taps:2))
        XCTAssertTrue(key.conflicts(with:Shortcut(key:47,modifiers:Shortcut.command,taps:2)))
        let old = try! JSONDecoder().decode(Shortcut.self,from:Data(#"{"key":47,"modifiers":1048576}"#.utf8))
        XCTAssertEqual(old,key)
        if case .pressed(let stroke) = PhysicalModifier.transition(key:56,rawFlags:Shortcut.shift|2) { XCTAssertEqual(stroke,left) } else { preconditionFailure() }
        if case .pressed(let stroke) = PhysicalModifier.transition(key:60,rawFlags:Shortcut.shift|4) { XCTAssertEqual(stroke,right) } else { preconditionFailure() }
        if case .interrupted = PhysicalModifier.transition(key:60,rawFlags:Shortcut.shift|6) {} else { preconditionFailure() }
        if case .interrupted = PhysicalModifier.transition(key:56,rawFlags:Shortcut.shift|Shortcut.command|2) {} else { preconditionFailure() }
        print("PASS: physical modifier identities, generic taps, timing, conflicts, legacy encoding")
    }
    func testCommandPeriodRecording() {
        // Left and right Command have different device bits, but the same mask.
        for command in [Shortcut.command | 0x08, Shortcut.command | 0x10] {
            for keyFlags in [UInt64(0), command] {
                var recorder = ShortcutRecorder()
                XCTAssertNil(recorder.changed(command))
                let shortcut = recorder.keyPressed(47,flags:keyFlags)
                XCTAssertEqual(shortcut,Shortcut(key:47,modifiers:Shortcut.command))
                XCTAssertNil(recorder.changed(0))
                let data = try! JSONEncoder().encode(shortcut)
                let restored = try! JSONDecoder().decode(Shortcut.self,from:data)
                XCTAssertEqual(restored,shortcut)
                // Same predicate used by KeyboardEngine for a key shortcut.
                XCTAssertTrue(restored.key == 47 && restored.modifiers == (command & Shortcut.mask) && restored.enabled)
            }
        }
        // Command may already be held when the recording button is clicked.
        var recorder = ShortcutRecorder()
        XCTAssertEqual(recorder.keyPressed(47,flags:Shortcut.command),Shortcut(key:47,modifiers:Shortcut.command))
        XCTAssertEqual(recorder.keyPressed(47,flags:0),Shortcut(key:47))
    }
    func testRecordingUsesHeldModifiersAndResets() {
        var recorder = ShortcutRecorder()
        XCTAssertNil(recorder.changed(Shortcut.command | Shortcut.shift))
        XCTAssertNil(recorder.changed(Shortcut.command))
        XCTAssertEqual(recorder.keyPressed(47,flags:0),Shortcut(key:47,modifiers:Shortcut.command))
        XCTAssertNil(recorder.changed(0))
        XCTAssertNil(recorder.changed(Shortcut.command))
        XCTAssertEqual(recorder.changed(0),Shortcut(modifiers:Shortcut.command))
        XCTAssertNil(recorder.changed(0))
        XCTAssertNil(recorder.changed(Shortcut.option))
        recorder.reset() // Escape, explicit cancellation, or a focus change.
        XCTAssertEqual(recorder.keyPressed(47,flags:0),Shortcut(key:47))
    }
    func testBackspaceResumesWordAfterSingleSpace() {
        var b = TypingBuffer(); b.append("ghbdtn"); b.boundary(" ")
        XCTAssertEqual(b.convertible,"ghbdtn"); XCTAssertEqual(b.suffix," ")
        b.backspace(cancelAuto:false); XCTAssertEqual(b.convertible,"ghbdtn"); b.reset()
        b.append("abc"); b.backspace(cancelAuto:true); XCTAssertEqual(b.text,"ab"); XCTAssertTrue(b.cancelled)
        b.reset(); XCTAssertFalse(b.cancelled); XCTAssertEqual(b.convertible,"")
    }
    func testRuleConditionsAndRegexValidation() {
        XCTAssertTrue(UserRule(text:"foo",mode:.exact).matches("FOO"))
        XCTAssertFalse(UserRule(text:"foo",mode:.exact,caseSensitive:true).matches("FOO"))
        XCTAssertTrue(UserRule(text:"foo",mode:.prefix).matches("foobar"))
        XCTAssertTrue(UserRule(text:"oo",mode:.contains).matches("foobar"))
        XCTAssertTrue(UserRule(text:"^foo[0-9]+$",mode:.regex).matches("foo12"))
        XCTAssertFalse(UserRule(text:"[",mode:.regex).valid)
        var pattern = UserRule(text:"^привет🙂$",mode:.regex)
        XCTAssertTrue(pattern.matches("ПРИВЕТ🙂"))
        pattern.caseSensitive = true
        XCTAssertFalse(pattern.matches("ПРИВЕТ🙂"))
        pattern.text = "["
        XCTAssertFalse(pattern.matches("привет🙂"))
        pattern.text = "^x$"
        XCTAssertTrue(pattern.matches("x"))
    }
    func testUserRulesDuringPartialTyping() {
        let rules = AutoRules(dictionary:"_P ghbdtn",triggers:"ghbdtn")
        XCTAssertFalse(rules.shouldConvert("ghbdtn",completed:false,userRules:[UserRule(text:"ghbdtn")]))
        XCTAssertTrue(rules.shouldConvert("ghbdtn",completed:false,userRules:[UserRule(text:"bd",mode:.contains)]))
        XCTAssertFalse(rules.shouldConvert("ghbdtn",completed:false,userRules:[UserRule(text:"ghb",mode:.prefix)]))
        XCTAssertFalse(rules.shouldConvert("ghbdtn",completed:false,userRules:[UserRule(text:"^ghb.*",mode:.regex)]))
        XCTAssertTrue(rules.shouldConvert("abc",completed:false,userRules:[UserRule(text:"abc",mode:.prefix,switches:true)]))
    }
    func testOriginalRuleFlags() {
        let prefix = OriginalRule(line:"_B ghb")!
        XCTAssertTrue(prefix.matches("GHBDTN")); XCTAssertFalse(prefix.matches("xghb"))
        let exact = OriginalRule(line:"_PC GHBDTN")!
        XCTAssertTrue(exact.matches("GHBDTN")); XCTAssertFalse(exact.matches("ghbdtn")); XCTAssertEqual(exact.flags,12)
        let rule = OriginalRule(line:"_PE hello")!
        XCTAssertEqual(rule.flags,20)
    }
    func testRuleOrderAndUserOverride() {
        let rules = AutoRules(dictionary:"_PE hello\n_B ghb\n_PD a",triggers:"ghbd\n")
        XCTAssertFalse(rules.shouldConvert("hello",completed:true,userRules:[]))
        XCTAssertTrue(rules.shouldConvert("ghbdtn",completed:true,userRules:[]))
        XCTAssertFalse(rules.shouldConvert("ghbdtn",completed:true,userRules:[UserRule(text:"ghbdtn")]))
        XCTAssertTrue(rules.shouldConvert("ghbd",completed:false,userRules:[]))
        XCTAssertFalse(rules.shouldConvert("a",completed:true,userRules:[]))
    }
}

var checks = 0
func XCTAssertTrue(_ value: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) { precondition(value(), "Expected true at \(file):\(line)"); checks += 1 }
func XCTAssertFalse(_ value: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(!value(), file:file, line:line) }
func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) { precondition(a == b, "\(a) != \(b) at \(file):\(line)"); checks += 1 }
func XCTAssertNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) { precondition(value == nil, "Expected nil at \(file):\(line)"); checks += 1 }
let tests = CoreTests()
tests.testRussianKeyboardAndPunctuation()
tests.testBundledEndings()
tests.testTrailingPunctuation()
tests.testPunctuationUserRulePriority()
tests.testEarlyCorrectionPunctuationUndo()
tests.testSelectionKeepsWhitespaceAndEmoji()
tests.testCaseToggle()
tests.testChordAfterOrdinaryTyping()
tests.testChordDoesNotFireAfterModifiedKey()
tests.testPhysicalTapSequences()
tests.testCommandPeriodRecording()
tests.testRecordingUsesHeldModifiersAndResets()
tests.testBackspaceResumesWordAfterSingleSpace()
tests.testRuleConditionsAndRegexValidation()
tests.testOriginalRuleFlags()
tests.testUserRulesDuringPartialTyping()
tests.testRuleOrderAndUserOverride()
print("PASS: \(checks) assertions")
let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
if let dictionary = try? String(contentsOf:root.appendingPathComponent("Resources/ps.dat.txt"),encoding:.utf8), let triggers = try? String(contentsOf:root.appendingPathComponent("Resources/triggers.dat.txt"),encoding:.utf8) {
    let actual = AutoRules(dictionary:dictionary,triggers:triggers,useModernTerms:true)
    tests.testBundledPunctuationCandidates(actual)
    for word in ["DSL","dsl"] {
        XCTAssertFalse(actual.shouldConvert(word,completed:false,userRules:[]))
    }
    XCTAssertTrue(actual.shouldConvert("ghb",completed:false,userRules:[]))
    XCTAssertTrue(actual.shouldConvert("рудд",completed:false,userRules:[]))
    for word in ["ghbdtn","rfr","руддщ"] { XCTAssertTrue(actual.shouldConvert(word,completed:true,userRules:[])) }
    for word in ["hello","привет","git","swift","a","я"] { XCTAssertFalse(actual.shouldConvert(word,completed:true,userRules:[])) }
    let words = ["hello","привет","git","swift","ghbdtn","rfr","руддщ"]
    let start = Date()
    for _ in 0..<100 { for word in words { _ = actual.shouldConvert(word,completed:true,userRules:[]) } }
    print("Rules: \(actual.count), average completed-word check: \(Date().timeIntervalSince(start)/700*1000) ms")
}
if let dictionary = try? String(contentsOf:root.appendingPathComponent("Resources/ps.dat.txt"),encoding:.utf8) {
    let parsed = dictionary.components(separatedBy:.newlines).compactMap(OriginalRule.init)
    let ordered = parsed.filter { $0.flags & 32 != 0 } + parsed.filter { $0.flags & 16 != 0 } + parsed.filter { $0.flags & 48 == 0 }
    let index = AutoRules(dictionary:dictionary)
    var samples = ["", "swift", "привет", "ghbdtn", "hello", "РУДДЩ", "test@example.com"]
    for (i,r) in parsed.enumerated() where i % 149 == 0 { samples += [r.text, "x"+r.text, r.text+"x", r.text.uppercased()] }
    for word in samples {
        var expected = false
        for r in ordered where r.matches(word) {
            if r.flags & 16 != 0 { expected = false; break }
            if r.flags & 128 == 0 { expected = true; break }
        }
        XCTAssertEqual(index.shouldConvert(word,completed:true,userRules:[]),expected)
    }
    print("PASS: indexed rules agree with sequential reference on \(samples.count) strings; \(checks) total assertions")
}

for global in [false,true] {
    for mode in AppMode.allCases {
        XCTAssertEqual(mode.automaticEnabled(global:global),mode == .automatic || (mode == .global && global))
        XCTAssertEqual(mode.manualEnabled,mode != .disabled)
    }
}
print("PASS: all 16 application-profile policy cases")

// Proofreading ranges must preserve original UTF-16 offsets, including emoji.
func fragments(_ text:String,_ ranges:[NSRange]) -> [String] { ranges.map { (text as NSString).substring(with:$0) } }
let typo = ProofreadingDiff(original:"Я замеря 🙂",corrected:"Я замеряю 🙂")
XCTAssertEqual(fragments("Я замеря 🙂",typo.removed),["замеря"])
XCTAssertEqual(fragments("Я замеряю 🙂",typo.inserted),["замеряю"])
let comma = ProofreadingDiff(original:"🙂 да но нет",corrected:"🙂 да, но нет")
XCTAssertEqual(comma.removed,[])
XCTAssertEqual(fragments("🙂 да, но нет",comma.inserted),[","])
let identical = ProofreadingDiff(original:"норм - 👩🏽‍💻\n42",corrected:"норм - 👩🏽‍💻\n42")
XCTAssertEqual(identical.removed,[])
XCTAssertEqual(identical.inserted,[])
let deletion = ProofreadingDiff(original:"очень очень хорошо",corrected:"очень хорошо")
XCTAssertEqual(fragments("очень очень хорошо",deletion.removed),["очень "])
XCTAssertEqual(deletion.inserted,[])
let hyphen = ProofreadingDiff(original:"где то",corrected:"где-то")
XCTAssertEqual(fragments("где то",hyphen.removed),[" "])
XCTAssertEqual(fragments("где-то",hyphen.inserted),["-"])
let empty = ProofreadingDiff(original:"",corrected:"текст")
XCTAssertEqual(empty.removed,[])
XCTAssertEqual(fragments("текст",empty.inserted),["текст"])
print("PASS: proofreading ranges, punctuation, whitespace, repetition and Unicode")

let choices = ProofreadingDiff(original:"Я хочю где то.",corrected:"Я хочу где-то!")
XCTAssertEqual(choices.edits.count,3)
XCTAssertEqual(choices.result(rejecting:[]),"Я хочу где-то!")
XCTAssertEqual(choices.result(rejecting:[0]),"Я хочю где-то!")
XCTAssertEqual(choices.result(rejecting:[1]),"Я хочу где то!")
XCTAssertEqual(choices.result(rejecting:[0,2]),"Я хочю где-то.")
XCTAssertEqual(choices.result(rejecting:Set(choices.edits.map(\.id))),choices.original)
let variants = ["", "а", "а а", "а, б", "🙂 б", "где-то", "где то", " а\nб ", "👩🏽‍💻 42", "б а а!"]
for before in variants {
    for after in variants {
        let diff = ProofreadingDiff(original:before,corrected:after)
        XCTAssertEqual(diff.result(rejecting:[]),after)
        XCTAssertEqual(diff.result(rejecting:Set(diff.edits.map(\.id))),before)
    }
}
print("PASS: independent proofreading choices and 100 round-trip pairs")
for before in variants {
    for after in variants {
        let diff = ProofreadingDiff(original:before,corrected:after,phrases:true)
        XCTAssertEqual(diff.result(rejecting:[]),after)
        XCTAssertEqual(diff.result(rejecting:Set(diff.edits.map(\.id))),before)
    }
}
print("PASS: phrase-level selection preserves both variants on 100 pairs")

let sentences = ProofreadingDiff(original:"Первое криво. Второе криво.",corrected:"Первое исправлено. Второе исправлено.",phrases:true)
XCTAssertEqual(sentences.edits.count,2)
XCTAssertEqual(sentences.result(rejecting:[0]),"Первое криво. Второе исправлено.")
XCTAssertEqual(ProcessingDepth.suggestsStructure("Типа написал ющер и наделал опечаток и где то тупил. Мы не будем прям за него все переписывать но очевиднок говно пофиксим."),false)
XCTAssertEqual(ProcessingDepth.suggestsStructure("Давай в четверг нет лучше в пятницу после обеда тут две вещи первое проверить 42 файла второе наверное написать Саше но обещать пока не буду"),true)
XCTAssertEqual(ProcessingDepth.suggestsStructure(String(repeating:"Сегодня мы обсуждаем разные важные вопросы. ",count:10)),false)
XCTAssertEqual(ProcessingDepth.suggestsStructure("Первое - проверить файлы.\nВторое - написать Саше.\nТретье - уточнить время. Нет, лучше пока ничего не обещать, нужно сначала всё проверить."),false)
XCTAssertEqual(ProcessingDepth.suggestsStructure("Нет лучше завтра"),false)
XCTAssertEqual(ProcessingDepth.suggestsStructure("Я очень очень рад и очень очень доволен тем как прошла встреча сегодня вечером мы обсудили планы на неделю."),false)
print("PASS: depth routing distinguishes rough dictation from typos, clean prose and lists")

var history = ActivityHistory()
var counts = ActivityCounts()
counts.symbols = 4
history.record(counts, day: 20261122, interval: 7)
counts.symbols = 5
counts.automatic = 1
history.record(counts, day: 20261123, interval: 0)
history.record(counts, day: 20261123, interval: 0)
let reopenedHistory = try JSONDecoder().decode(ActivityHistory.self, from: JSONEncoder().encode(history))
XCTAssertNil(reopenedHistory.day(20261121))
XCTAssertEqual(reopenedHistory.day(20261122)?.totals.symbols, 4)
XCTAssertEqual(reopenedHistory.day(20261123)?[0].symbols, 10)
XCTAssertEqual(reopenedHistory.day(20261123)?.totals.automatic, 2)
XCTAssertEqual(reopenedHistory.day(20261124)?.totals.symbols, 0)
print("PASS: local activity separates midnight, unavailable history and known zero")

let supportEncoder = JSONEncoder()
let supportDecoder = JSONDecoder()
var invitation = SupportInvitation()
XCTAssertEqual(SupportInvitation.conversionThreshold, 6)
for _ in 1...5 {
    XCTAssertFalse(invitation.recordConversion())
    XCTAssertNil(invitation.visibleID)
}
invitation = try supportDecoder.decode(SupportInvitation.self, from: supportEncoder.encode(invitation))
XCTAssertTrue(invitation.recordConversion())
let supportID = invitation.visibleID
XCTAssertTrue(supportID != nil)
XCTAssertFalse(invitation.wasPresented)
XCTAssertFalse(invitation.recordConversion())
invitation.markPresented()
XCTAssertTrue(invitation.wasPresented)
XCTAssertEqual(invitation.visibleID, supportID)
invitation = try supportDecoder.decode(SupportInvitation.self, from: supportEncoder.encode(invitation))
XCTAssertTrue(invitation.wasPresented)
XCTAssertEqual(invitation.visibleID, supportID)
XCTAssertNil(invitation.open { false })
XCTAssertEqual(invitation.visibleID, supportID)

var optedOut = invitation
optedOut.dismiss()
XCTAssertNil(optedOut.visibleID)
XCTAssertFalse(optedOut.recordConversion())
let restartedOptOut = try supportDecoder.decode(SupportInvitation.self, from: supportEncoder.encode(optedOut))
XCTAssertNil(restartedOptOut.visibleID)

XCTAssertEqual(invitation.open { true }, supportID)
XCTAssertNil(invitation.visibleID)
var attemptedAgain = false
XCTAssertNil(invitation.open {
    attemptedAgain = true
    return true
})
XCTAssertFalse(attemptedAgain)
let restartedHidden = try supportDecoder.decode(SupportInvitation.self, from: supportEncoder.encode(invitation))
XCTAssertNil(restartedHidden.visibleID)
XCTAssertTrue(restartedHidden.wasPresented)

let legacyID = UUID()
let legacyShown = Data("""
{"cycle":"\(legacyID.uuidString)","shown":true,"dismissed":false,"remindAfter":800000000}
""".utf8)
var migratedShown = try supportDecoder.decode(SupportInvitation.self, from: legacyShown)
XCTAssertNil(migratedShown.visibleID)
for _ in 1...6 { _ = migratedShown.recordConversion() }
XCTAssertEqual(migratedShown.visibleID, legacyID)
XCTAssertFalse(migratedShown.wasPresented)
let legacyUnqualified = Data(#"{"shown":false,"dismissed":false}"#.utf8)
let migratedUnqualified = try supportDecoder.decode(SupportInvitation.self, from: legacyUnqualified)
XCTAssertNil(migratedUnqualified.visibleID)
XCTAssertFalse(migratedUnqualified.wasPresented)
let legacyDismissed = Data(#"{"shown":true,"dismissed":true}"#.utf8)
var migratedDismissed = try supportDecoder.decode(SupportInvitation.self, from: legacyDismissed)
for _ in 1...6 { XCTAssertFalse(migratedDismissed.recordConversion()) }
XCTAssertNil(migratedDismissed.visibleID)
print("PASS: shared GitHub invitation qualifies on the sixth completion and preserves presentation, dismissal, and migration")

let date = Date(timeIntervalSince1970: 1_795_300_000)
let installationID = UUID()
let requestID = UUID()
let day = UsageCapture.day(at: date)
let active = UsageEnvelope(day: day, version: "2.0.6", os: "14.8.0", event: .activeDay(first: true))
let readiness = UsageEnvelope(day: day, version: "2.0.6", os: "14.8.0", event: .keyboardReady)
let request = try UsageCapture.request(token: "phc_fixture_capture_only", installation: installationID,
    events: [active, readiness], version: "2.0.6", requestID: requestID, attempt: 1, created: date, now: date)
XCTAssertEqual(request.url, UsageCapture.endpoint)
XCTAssertEqual(request.httpMethod, "POST")
XCTAssertEqual(request.value(forHTTPHeaderField: "PostHog-Request-Id"), requestID.uuidString)
let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
let sent = payload["batch"] as! [[String: Any]]
let event = sent[0]
let properties = event["properties"] as! [String: Any]
let options = event["options"] as! [String: Any]
XCTAssertEqual(event["timestamp"] as? String, day + "T00:00:00.000Z")
XCTAssertEqual(event["distinct_id"] as? String, installationID.uuidString)
XCTAssertEqual(event["uuid"] as? String, active.id.uuidString.lowercased())
XCTAssertEqual(Set(properties.keys), ["schema_version", "app_version", "macos_version", "$geoip_disable", "first_active_day"])
XCTAssertEqual(options["process_person_profile"] as? Bool, false)
XCTAssertEqual(options["disable_skew_correction"] as? Bool, true)
let serverResponse = try JSONSerialization.data(withJSONObject: ["results": [
    active.id.uuidString.lowercased(): ["result": "ok"],
    readiness.id.uuidString.lowercased(): ["result": "retry"]
]])
XCTAssertEqual(UsageCapture.awaitingRetry(status: 200, body: serverResponse, in: [active, readiness]), [readiness])
XCTAssertEqual(UsageCapture.awaitingRetry(status: 503, body: Data(), in: [active, readiness]), [active, readiness])
XCTAssertEqual(UsageCapture.awaitingRetry(status: 401, body: Data(), in: [active, readiness]), [])
XCTAssertEqual(UsageCapture.validToken("phx_private_key"), false)
print("PASS: PostHog packet allowlist, UTC timestamp, stable IDs and partial retries")
