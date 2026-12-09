import AppKit
import Combine

final class ConversionDiagnostics: ObservableObject {
    enum Stage: String, Encodable { case boundary, whileTyping, buffer, keyboard, replacement }

    struct Context: Encodable {
        let application: String?
        let inputSource: String
        let appMode: String
        let automaticEnabled: Bool
        let focusedElementExposed: Bool?
    }

    struct Event: Encodable {
        let elapsedMilliseconds: Int
        let stage: Stage
        let reason: String
        let context: Context?
        let boundary: String?
        let wordLength: Int?
        let endsInPunctuation: Bool?
    }

    struct Configuration: Encodable {
        let englishInputSource: String
        let russianInputSource: String
        let automaticByDefault: Bool
        let noTabEnter: Bool
        let noRepeatCorrection: Bool
        let cancellationKeys: [UInt16]
        let bundledRuleCount: Int
        let enabledUserRuleCount: Int
        let keyboardRunning: Bool
        let keyboardBlocker: String?
        let tapDisableCount: Int
        let maxKeyboardCallbackMilliseconds: Double
    }

    @Published private(set) var isRecording = false
    private(set) var hasSession = false
    private let capacity: Int
    private var recorded: [Event] = []
    private var dropped = 0
    private var startedAt = DispatchTime.now()

    init(capacity: Int = 400) { self.capacity = max(1, capacity) }

    func start() {
        startedAt = .now()
        recorded.removeAll(keepingCapacity: true)
        dropped = 0
        hasSession = true
        isRecording = true
    }

    func stop() { isRecording = false }

    func record(_ stage: Stage, _ reason: String, context: Context? = nil, boundary: String? = nil,
                wordLength: Int? = nil, endsInPunctuation: Bool? = nil) {
        guard isRecording else { return }
        // A protected session may last for many events. Keep only the transition.
        if reason == "secureInput", !recorded.isEmpty,
           recorded[(dropped + recorded.count - 1) % capacity].reason == reason { return }
        let elapsed = (DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds) / 1_000_000
        let event = Event(elapsedMilliseconds: Int(elapsed), stage: stage, reason: reason, context: context,
                          boundary: boundary, wordLength: wordLength, endsInPunctuation: endsInPunctuation)
        if recorded.count == capacity {
            recorded[dropped % capacity] = event
            dropped += 1
        } else {
            recorded.append(event)
        }
    }

    func report(configuration: Configuration, example: String) throws -> Data {
        struct Report: Encodable {
            let schemaVersion = 1
            let puntoVersion: String
            let puntoBuild: String
            let macOS: String
            let architecture: String
            let configuration: Configuration
            let installedAppVersions: [String: String]
            let overwrittenEvents: Int
            let events: [Event]
            let userProvidedExample: String?
        }
        let next = dropped % capacity
        let ordered = Array(recorded[next...]) + recorded[..<next]
        let identifiers = Set(ordered.compactMap { $0.context?.application })
        let versions = identifiers.reduce(into: [String: String]()) { result, id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                  let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return }
            result[id] = version
        }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let example = example.trimmingCharacters(in: .whitespacesAndNewlines)
        let report = Report(
            puntoVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            puntoBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
            macOS: ProcessInfo.processInfo.operatingSystemVersionString, architecture: architecture,
            configuration: configuration, installedAppVersions: versions, overwrittenEvents: dropped,
            events: ordered, userProvidedExample: example.isEmpty ? nil : example)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report)
    }
}
