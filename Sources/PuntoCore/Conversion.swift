import Foundation

public enum LayoutConversion {
    // Russian Apple keyboard. Punctuation is part of the physical key map.
    public static let english = "§qwertyuiop[]asdfghjkl;'\\`zxcvbnm,./±@#$%^&*QWERTYUIOP{}ASDFGHJKL:\"|~ZXCVBNM<>?"
    public static let russian = ">йцукенгшщзхъфывапролджэё]ячсмитьбю/<\"№%:,.;ЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЁ[ЯЧСМИТЬБЮ?"
    public static let russianPC = "ёйцукенгшщзхъфывапролджэ\\]ячсмитьбю.Ё\"№;%:?*ЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭ/[ЯЧСМИТЬБЮ,"
    private static func mapping(_ from: String, _ to: String) -> [Character: Character] {
        Dictionary(zip(from, to), uniquingKeysWith: { first, _ in first })
    }
    private static let toMac = mapping(english, russian)
    private static let fromMac = mapping(russian, english)
    private static let toPC = mapping(english, russianPC)
    private static let fromPC = mapping(russianPC, english)
    private static let macToPC = mapping(russian, russianPC)

    public static func normalizeRussian(_ text: String) -> String {
        String(text.map { macToPC[$0] ?? $0 })
    }

    public static func convert(_ text: String, toRussian: Bool, pc: Bool = false) -> String {
        let map = toRussian ? (pc ? toPC : toMac) : (pc ? fromPC : fromMac)
        return String(text.map { map[$0] ?? $0 })
    }
    public static func selection(_ text: String, pc: Bool = false) -> String {
        var result = "", word = ""
        func flush() {
            guard !word.isEmpty else { return }
            let hasRussian = word.unicodeScalars.contains { (0x400...0x4ff).contains($0.value) }
            result += convert(word, toRussian: !hasRussian, pc: pc)
            word = ""
        }
        for c in text {
            if c.isWhitespace { flush(); result.append(c) } else { word.append(c) }
        }
        flush()
        return result
    }
    public static func changeCase(_ text: String) -> String {
        text == text.uppercased() ? text.lowercased() : text.uppercased()
    }
}

/// Keep internal physical keys intact when separating terminal punctuation.
public enum TrailingPunctuation {
    public struct Endings {
        // extract-endings.py writes sorted, LF-terminated UTF-8. Keep one
        // read-only file and line offsets instead of 139k individual strings.
        private let data: Data
        private let offsets: [UInt32]

        public init(resources: URL) {
            let url = resources.appendingPathComponent("endings.dat.txt")
            let bytes = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
            var lines: [UInt32] = [0]
            lines.reserveCapacity(bytes.count / 20 + 1)
            bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                for i in buffer.indices where buffer[i] == 10 { lines.append(UInt32(i + 1)) }
            }
            if lines.last != UInt32(bytes.count) { lines.append(UInt32(bytes.count)) }
            data = bytes
            offsets = lines
        }

        public func contains(_ converted: String) -> Bool {
            guard !data.isEmpty else { return true }
            var word = converted.lowercased().precomposedStringWithCanonicalMapping
            if word.contains("ё") { word = word.replacingOccurrences(of: "ё", with: "е") }
            guard !word.isEmpty else { return false }
            return word.withUTF8 { key in
                data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    var low = 0, high = offsets.count - 1
                    while low < high {
                        let mid = (low + high) / 2
                        let start = Int(offsets[mid]), end = Int(offsets[mid + 1])
                        let length = end - start - (bytes[end - 1] == 10 ? 1 : 0)
                        let order = memcmp(bytes.baseAddress! + start, key.baseAddress!, min(length, key.count))
                        if order == 0 && length == key.count { return true }
                        if order < 0 || (order == 0 && length < key.count) { low = mid + 1 }
                        else { high = mid }
                    }
                    return false
                }
            }
        }
    }

    public static func split(_ text: String) -> (word: String, suffix: String) {
        let suffix = text.reversed().prefix { $0 == "," || $0 == "." }
        return (String(text.dropLast(suffix.count)), String(suffix.reversed()))
    }

    public static func conversionCandidate(
        _ text: String,
        isRussianWord: (String) -> Bool = { _ in false },
        decision: (String) -> AutoRules.Decision,
        shouldConvert: (String) -> Bool
    ) -> (word: String, suffix: String)? {
        // Preserve visible punctuation on vocabulary matches only. For other
        // words a comma or period can itself be a Russian letter (pyf. → знаю).
        let suffix = text.reversed().prefix { ".,!?:;)»…".contains($0) }
        if !suffix.isEmpty && suffix.count < text.count {
            let full = decision(text)
            if full == .userRuleBlocks { return nil }
            if full == .userRuleAllows { return shouldConvert(text) ? (text, "") : nil }
            let stem = String(text.dropLast(suffix.count))
            switch decision(stem) {
            case .knownTerm, .userRuleBlocks: return nil
            case .termSource, .userRuleAllows:
                return shouldConvert(stem) ? (stem, String(suffix.reversed())) : nil
            default: break
            }
        }
        guard text.last == "," || text.last == "." else {
            return shouldConvert(text) ? (text, "") : nil
        }
        // Keep the longest known spelling, including a letter before punctuation
        // (pyf., → знаю,). A dictionary hit never authorizes switching by itself.
        var word = text
        while !word.isEmpty {
            let rule = decision(word)
            if rule == .userRuleBlocks || rule == .knownTerm { return nil }
            let hasEnding = word.last == "," || word.last == "."
            if rule == .userRuleAllows || !hasEnding || isRussianWord(word) {
                if shouldConvert(word) { return (word, String(text.dropFirst(word.count))) }
                break
            }
            word.removeLast()
        }
        return word != text && shouldConvert(text) ? (text, "") : nil
    }

    /// After an early correction, visible punctuation belongs to both undo texts.
    public static func originalContinuation(_ text: String, convert: (String) -> String) -> String {
        text.map { $0 == "," || $0 == "." ? String($0) : convert(String($0)) }.joined()
    }
}

public struct UserRule: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var text: String
    public var mode: Mode = .exact
    public var caseSensitive = false
    public var switches = false
    public var enabled = true
    public enum Mode: String, Codable, CaseIterable { case exact, prefix, contains, regex }
    public init(text: String, mode: Mode = .exact, caseSensitive: Bool = false, switches: Bool = false) {
        self.text = text; self.mode = mode; self.caseSensitive = caseSensitive; self.switches = switches
    }
    // Cache only rule patterns, never text being typed. Bound the cache even
    // while the user is editing a pattern in Settings.
    private final class Pattern {
        let expression: NSRegularExpression?
        init(_ text: String, caseSensitive: Bool) {
            expression = try? NSRegularExpression(pattern:text, options:caseSensitive ? [] : .caseInsensitive)
        }
    }
    private static let patterns: NSCache<NSString, Pattern> = {
        let cache = NSCache<NSString, Pattern>()
        cache.countLimit = 128
        return cache
    }()
    private var expression: NSRegularExpression? {
        let key = ((caseSensitive ? "s" : "i") + text) as NSString
        if let cached = Self.patterns.object(forKey:key) { return cached.expression }
        let pattern = Pattern(text, caseSensitive:caseSensitive)
        Self.patterns.setObject(pattern, forKey:key)
        return pattern.expression
    }
    public var valid: Bool { !text.isEmpty && (mode != .regex || expression != nil) }
    public func matches(_ value: String) -> Bool {
        guard enabled, !text.isEmpty else { return false }
        switch mode {
        case .regex:
            return expression?.firstMatch(in:value, range:NSRange(location:0, length:value.utf16.count)) != nil
        case .exact, .prefix, .contains:
            let a = caseSensitive ? value : value.lowercased(), b = caseSensitive ? text : text.lowercased()
            if mode == .exact { return a == b }
            if mode == .prefix { return a.hasPrefix(b) }
            return a.contains(b)
        }
    }
}

public struct OriginalRule: Sendable {
    public let text: String
    public let flags: Int
    public let folded: String
    public init?(line: String) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("PSVersion=") else { return nil }
        if line.hasPrefix("_"), let space = line.firstIndex(of: " ") {
            let prefix = line[..<space]
            var f = 0
            for (c, bit) in [("B",2),("P",4),("C",8),("E",16),("A",32),("D",128)] where prefix.contains(c) { f |= bit }
            if f & 6 == 0 { f |= 64 }
            flags = f; text = String(line[line.index(after: space)...])
        } else { flags = 64; text = line }
        folded = text.lowercased()
    }
    public func matches(_ word: String) -> Bool {
        let a = flags & 8 != 0 ? word : word.lowercased()
        let b = flags & 8 != 0 ? text : folded
        if flags & 4 != 0 { return a == b }
        if flags & 2 != 0 { return a.hasPrefix(b) }
        return a.contains(b)
    }
}

public final class AutoRules {
    public enum Decision: String {
        case invalidWord, userRuleAllows, userRuleBlocks, triggerMissing, pendingUserRule
        case dictionaryAllows, dictionaryBlocks, dictionaryMiss, knownTerm, termSource

        public var converts: Bool { self == .userRuleAllows || self == .dictionaryAllows || self == .termSource }
    }

    public let count: Int
    private var triggers: Set<String> = []
    // Each state represents a rule prefix. Keep the first applicable rank
    // for each scope, since the dictionary order also resolves allow vs block.
    private struct RuleIndex {
        private struct Edge: Hashable {
            let parent: Int32
            let symbol: Int32
        }
        private struct State {
            var anywhere = Int32.max
            var prefix = Int32.max
            var exact = Int32.max
        }
        private var symbols: [Character: Int32] = [:]
        private var edges: [Edge: Int32] = [:]
        private var states = [State()]

        mutating func add(_ text: String, flags: Int, rank: Int32) {
            if flags & 4 != 0 && flags & 128 != 0 && flags & 16 == 0 { return }
            var node: Int32 = 0
            for character in text {
                let symbol = symbols[character] ?? Int32(symbols.count)
                if symbols[character] == nil { symbols[character] = symbol }
                let edge = Edge(parent: node, symbol: symbol)
                if let next = edges[edge] {
                    node = next
                } else {
                    node = Int32(states.count)
                    edges[edge] = node
                    states.append(State())
                }
            }
            let i = Int(node)
            if flags & 4 != 0 { states[i].exact = min(states[i].exact, rank) }
            else if flags & 2 != 0 { states[i].prefix = min(states[i].prefix, rank) }
            else { states[i].anywhere = min(states[i].anywhere, rank) }
        }

        func firstMatch(_ text: String) -> Int32 {
            guard !edges.isEmpty else { return .max }
            let ids = text.map { symbols[$0] ?? -1 }
            var best = Int32.max
            for start in ids.indices {
                var node: Int32 = 0
                for end in start..<ids.count {
                    guard let next = edges[Edge(parent:node, symbol:ids[end])] else { break }
                    node = next
                    let state = states[Int(node)]
                    best = min(best, state.anywhere)
                    if start == 0 {
                        best = min(best, state.prefix)
                        if end == ids.count - 1 { best = min(best, state.exact) }
                    }
                }
            }
            return best
        }
    }

    private var sensitive = RuleIndex()
    private var insensitive = RuleIndex()
    private let blocked: [Bool]
    // Keep the original dictionary reproducible. Only the live vocabulary adds
    // exact terms, after user rules and before the legacy substring matches.
    private static let yoTerms: Set<String> = [
        "её", "ещё", "неё", "нём", "идёт", "чём", "счёт", "ушёл", "днём", "чё",
        "даёт", "чёрный", "трёх", "звёзды", "учёные", "чёрт", "шёл", "путём",
        "лёд", "звёзд", "поёт", "вёл", "чёрные", "вошёл", "слёзы", "зашёл",
        "пёс", "идёшь", "мёртвых", "съёмки", "шьёт", "сжёг"
    ]
    private static let terms: Set<String> = [
        "llm", "llms", "json", "jsx", "jwt", "cv", "lgtm", "diy",
        "lmao", "rofl", "ngl", "irl", "idc", "tbh", "tldr", "lfg", "rly",
        "ллм", "ллмы", "ллмка", "ллмки", "ллмок", "гпт", "чатгпт", "чатжпт", "иишка",
        "впн", "фпс", "тг", "тгк", "дс", "тт", "пж", "пжл", "пжлст", "кмк", "нзч",
        "омг", "лмао", "ггвп", "чд", "чз", "чзх"
    ]
    // Only opt into new reverse mappings when the source is unambiguous.
    // For instance, protecting тг must not force nu to switch.
    private static let extraSources = Set(["ллм", "ллмки", "иишка", "кмк", "нзч", "ггвп"].map {
        LayoutConversion.convert($0, toRussian: false)
    })
    private static let termSources = Set(terms.map {
        LayoutConversion.convert($0, toRussian: $0.first!.isASCII)
    })
    private static let appleYoSources = Set(yoTerms.map { LayoutConversion.convert($0, toRussian: false) })
    private static let pcYoSources = Set(yoTerms.map { LayoutConversion.convert($0, toRussian: false, pc: true) })
    private let useModernTerms: Bool
    public init(dictionary: String = "", triggers: String = "", useModernTerms: Bool = false) {
        self.useModernTerms = useModernTerms
        let parsed = dictionary.components(separatedBy: .newlines).compactMap(OriginalRule.init)
        let rules = parsed.filter { $0.flags & 32 != 0 } + parsed.filter { $0.flags & 16 != 0 } + parsed.filter { $0.flags & 48 == 0 }
        count = rules.count
        blocked = rules.map { $0.flags & 16 != 0 }
        for (rank,rule) in rules.enumerated() {
            if rule.flags & 8 != 0 { sensitive.add(rule.text, flags:rule.flags, rank:Int32(rank)) }
            else { insensitive.add(rule.folded, flags:rule.flags, rank:Int32(rank)) }
        }
        self.triggers = Set(triggers.components(separatedBy: .newlines).filter { !$0.isEmpty }.map { $0.lowercased() })
        if useModernTerms {
            // Defer early triggers such as фп until we can distinguish фпс.
            for term in Self.terms {
                for end in term.indices { self.triggers.remove(String(term[..<end])) }
            }
        }
    }
    public func shouldConvert(_ word: String, completed: Bool, userRules: [UserRule]) -> Bool {
        decision(for: word, completed: completed, userRules: userRules).converts
    }

    public func decision(for word: String, completed: Bool, userRules: [UserRule], typedWord: String? = nil, pc: Bool = false) -> Decision {
        guard !word.isEmpty, word.count < 256 else { return .invalidWord }
        let typed = typedWord ?? word
        for rule in userRules where completed || rule.mode == .prefix || rule.mode == .regex {
            // Exact rules can contain what the user typed on the Apple keyboard.
            // Keep matching the dictionary spelling for rules saved in that form.
            if rule.matches(word) || (rule.mode == .exact && typed != word && rule.matches(typed)) {
                return rule.switches ? .userRuleAllows : .userRuleBlocks
            }
        }
        let folded = word.lowercased()
        if useModernTerms {
            // Apple ё normalizes to a backslash for the legacy index. Use
            // the actual spelling and the active physical map for these terms.
            let literal = typed == word ? folded : typed.lowercased()
            if Self.terms.contains(literal) || Self.yoTerms.contains(literal) { return .knownTerm }
            if completed && (Self.extraSources.contains(literal) ||
                (pc ? Self.pcYoSources : Self.appleYoSources).contains(literal)) { return .termSource }
        }
        if !completed {
            guard triggers.contains(folded) else { return .triggerMissing }
            // Before accepting a trigger the original checks whether the typed prefix
            // could still grow into an active literal user rule. Contains rules are
            // evaluated on completion; they must not suppress a trigger mid-word.
            for rule in userRules where rule.enabled && rule.mode != .regex && rule.valid {
                let a = rule.caseSensitive ? rule.text : rule.text.lowercased()
                let b = rule.caseSensitive ? word : word.lowercased()
                let typedPrefix = rule.caseSensitive ? typed : typed.lowercased()
                if a.hasPrefix(b) || (rule.mode == .exact && a.hasPrefix(typedPrefix)) { return .pendingUserRule }
            }
            // A trigger is a shortcut for checking a token early. Require the
            // ordinary dictionary to agree before switching during typing.
        }
        // Select the earliest matching rule, preserving the original's A / E / ordinary ordering.
        let rank = min(insensitive.firstMatch(folded), sensitive.firstMatch(word))
        guard rank != .max else { return .dictionaryMiss }
        if blocked[Int(rank)] { return .dictionaryBlocks }
        if useModernTerms && completed && Self.termSources.contains(folded) { return .termSource }
        return .dictionaryAllows
    }
}

public struct Shortcut: Codable, Equatable {
    public var key: UInt16?
    public var modifiers: UInt64
    /// Absent for the original single key/chord representation.
    public var taps: Int?
    public init(key: UInt16? = nil, modifiers: UInt64 = 0, taps: Int? = nil) {
        self.key = key; self.modifiers = modifiers; self.taps = taps
    }
    public var enabled: Bool { key != nil || modifiers != 0 }
    public static let command: UInt64 = 1 << 20, option: UInt64 = 1 << 19, shift: UInt64 = 1 << 17, control: UInt64 = 1 << 18
    public static let mask = command | option | shift | control
}

/// Keeps held modifiers separate from the peak used for modifier-only chords.
public struct ShortcutRecorder {
    private var held: UInt64 = 0
    private var peak: UInt64 = 0
    public init() {}
    public mutating func changed(_ flags: UInt64) -> Shortcut? {
        held = flags & Shortcut.mask
        peak |= held
        guard held == 0, peak != 0 else { return nil }
        let shortcut = Shortcut(modifiers: peak)
        reset()
        return shortcut
    }
    public mutating func keyPressed(_ key: UInt16, flags: UInt64) -> Shortcut {
        let shortcut = Shortcut(key: key, modifiers: (flags & Shortcut.mask) | held)
        reset()
        return shortcut
    }
    public mutating func reset() { held = 0; peak = 0 }
}

/// Fires a modifier chord only after release, and never after a character was used with it.
public struct ChordTracker {
    private var peak: UInt64 = 0
    private var interrupted = false
    public init() {}
    public mutating func keyPressed() { if peak != 0 { interrupted = true } }
    public mutating func changed(_ flags: UInt64) -> UInt64? {
        let flags = flags & Shortcut.mask
        if flags == 0 {
            let result = !interrupted && peak != 0 ? peak : nil
            peak = 0; interrupted = false
            return result
        }
        peak |= flags
        return nil
    }
    public mutating func reset() { peak = 0; interrupted = false }
}

public struct TypingBuffer {
    public private(set) var text = ""
    public private(set) var previousWord = ""
    public private(set) var separator = ""
    public private(set) var cancelled = false
    public init() {}
    public mutating func append(_ s: String) {
        if text.isEmpty { previousWord = ""; separator = "" }
        text += s
        if text.count > 256 { reset() }
    }
    public mutating func boundary(_ s: String) { previousWord = text; separator = s; text = ""; cancelled = false }
    public mutating func backspace(cancelAuto: Bool) {
        if !text.isEmpty { text.removeLast() }
        else if separator == " " && !previousWord.isEmpty {
            // Original rawTextBuffer retains the word through one delimiter; erasing
            // that delimiter resumes the same word (observed on Punto 2.1.5).
            text = previousWord; previousWord = ""; separator = ""
        } else { reset() }
        cancelled = cancelled || cancelAuto
    }
    public mutating func cancelAuto() { cancelled = true }
    public mutating func reset() { text = ""; previousWord = ""; separator = ""; cancelled = false }
    public var convertible: String { text.isEmpty ? previousWord : text }
    public var suffix: String { text.isEmpty ? separator : "" }
}
