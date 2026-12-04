import CoreServices
import Foundation
import NaturalLanguage
import Observation
import Translation

/// Dictionary definition (offline, Dictionary.app) plus on-device translation. Idle until a lookup.
@Observable final class TranslateService {
    static func cleanDefinition(_ raw: String) -> String {
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > 600 ? String(flat.prefix(600)) + "…" : flat
    }

    /// Unknown source -> true (let the Translation framework figure it out).
    static func needsTranslation(source: String?, target: String) -> Bool {
        func code(_ id: String) -> String? { Locale.Language(identifier: id).languageCode?.identifier }
        guard let source, let s = code(source) else { return true }
        return s != code(target)
    }

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var hotKey: HotKey?

    var query = ""   // what the text field holds, edited freely while a lookup runs
    /// The text being looked up; results belong to it.
    private(set) var pending = ""
    private(set) var definition: String?
    private(set) var translation: String?
    private(set) var isTranslating = false
    private(set) var translationFailed = false
    private(set) var sourceLanguage: String?
    var translationConfiguration: TranslationSession.Configuration?

    var targetName: String { Locale.current.localizedString(forIdentifier: preferences.translateTarget) ?? targetLabel }
    var targetLabel: String { (Locale.Language(identifier: preferences.translateTarget).languageCode?.identifier ?? preferences.translateTarget).uppercased() }

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    func start() { syncHotKey() }

    func lookUp(_ text: String) {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))   // as much as SelectedText takes
        query = text
        pending = text
        definition = nil; translation = nil; sourceLanguage = nil
        isTranslating = false; translationFailed = false
        guard !text.isEmpty else { return }

        let words = text.split(whereSeparator: \.isWhitespace).count
        if words <= 3,
           let raw = DCSCopyTextDefinition(nil, text as CFString, CFRange(location: 0, length: (text as NSString).length))?
               .takeRetainedValue() as String? {
            definition = Self.cleanDefinition(raw)
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let source = recognizer.dominantLanguage?.rawValue
        sourceLanguage = source.map { (Locale.Language(identifier: $0).languageCode?.identifier ?? $0).uppercased() }
        // A word or two is often a guess: only skip the translation when it's a sure one or the dictionary knows it.
        let unsure = words <= 2 && definition == nil && (recognizer.languageHypotheses(withMaximum: 1).values.first ?? 0) < 0.8
        guard unsure || Self.needsTranslation(source: source, target: preferences.translateTarget) else { return }
        isTranslating = true
        let target = Locale.Language(identifier: preferences.translateTarget)
        if translationConfiguration?.target == target {
            translationConfiguration?.invalidate() // re-runs .translationTask
        } else {
            translationConfiguration = .init(source: nil, target: target)
        }
    }

    /// `source`: the language the translation really came from, which beats our guess.
    func receive(translation: String?, for text: String, source: Locale.Language? = nil) {
        guard text == pending else { return }
        if let code = source?.languageCode?.identifier { sourceLanguage = code.uppercased() }
        isTranslating = false
        self.translation = translation
        translationFailed = translation == nil
    }

    /// Holds the hot key only while the feature is on; re-arms on every preference change.
    private func syncHotKey() {
        withObservationTracking {
            _ = preferences.isEnabled(.translate)
        } onChange: { [weak self] in
            Task { @MainActor in self?.syncHotKey() }
        }
        guard preferences.isEnabled(.translate) else { hotKey = nil; return }
        guard hotKey == nil else { return }
        hotKey = HotKey(keyCode: HotKey.keyD, modifiers: HotKey.controlOption) { [weak self] in
            guard let self else { return }
            let text = SelectedText.current()
            model.show(.translate)
            if let text { lookUp(text) }
        }
    }
}
