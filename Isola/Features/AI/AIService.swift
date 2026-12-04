import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device Apple Intelligence chat. Nothing runs until the user asks.
@Observable final class AIService {
    static func buildPrompt(question: String, attached: String?) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let a = attached?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty else { return q }
        return "Text:\n\(a)\n\nQuestion: \(q.isEmpty ? "Summarize this in 2-3 sentences." : q)"
    }

    /// What was copied last, when that is text. History lists pinned items first, so its first text can be an old one.
    static func latestText(_ items: [ClipItem]) -> String? {
        guard let last = items.max(by: { $0.date < $1.date }), last.kind == .text else { return nil }
        return last.text
    }

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var task: Task<Void, Never>?

    var prompt = ""
    var attachedText: String?
    private(set) var answer = ""
    private(set) var isResponding = false

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    /// nil when the on-device model is ready.
    var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard case .unavailable(let reason) = SystemLanguageModel.default.availability else { return nil }
            switch reason {
            case .deviceNotEligible: return "This Mac doesn't support Apple Intelligence"
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in System Settings"
            case .modelNotReady: return "The model is still downloading"
            @unknown default: return "On-device model unavailable"
            }
        }
        #endif
        return "Needs macOS 26 with Apple Intelligence"
    }

    func start() { syncHotKey() }

    func ask() {
        let text = Self.buildPrompt(question: prompt, attached: attachedText)
        guard !text.isEmpty, unavailableReason == nil else { return }
        task?.cancel()
        answer = ""
        isResponding = true
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            task = Task { await stream(text) }
        }
        #endif
    }

    func summarize(_ text: String) {
        attachedText = String(text.prefix(4000))
        prompt = ""
        ask()
    }

    /// With Clipboard History off, its list is old news.
    var clipboardIsOn: Bool { preferences.isEnabled(.clipboard) }

    var isEmpty: Bool { prompt.isEmpty && answer.isEmpty && attachedText == nil && !isResponding }

    /// The hot key's selection: a new text starts over, so an old answer doesn't sit under it.
    func attach(_ text: String?) {
        if text != nil { reset() }
        attachedText = text
    }

    func reset() {
        task?.cancel()
        task = nil
        prompt = ""; answer = ""; attachedText = nil
        isResponding = false
    }

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    private func stream(_ text: String) async {
        let session = LanguageModelSession(instructions: "You are a concise assistant living in the Mac's notch. Answer in at most 4 short sentences unless asked for more. Plain text, no markdown.")
        do {
            for try await snapshot in session.streamResponse(to: text) where !Task.isCancelled { answer = snapshot.content }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { answer = Self.message(for: error) }
        }
        if !Task.isCancelled { isResponding = false }
    }

    /// macOS 27 throws LanguageModelError, macOS 26 the older GenerationError.
    @available(macOS 26, *)
    static func message(for error: any Error) -> String {
        let tooLong = "That's too long for the on-device model."
        let refused = "I can't help with that one."
        let language = "The on-device model doesn't know this language."
        if #available(macOS 27, *), let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return tooLong
            case .guardrailViolation, .refusal: return refused
            case .unsupportedLanguageOrLocale: return language
            default: break
            }
        } else if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return tooLong
            case .guardrailViolation, .refusal: return refused
            case .unsupportedLanguageOrLocale: return language
            default: break
            }
        }
        return "Couldn't answer that. Try again."
    }
    #endif

    private func syncHotKey() {
        withObservationTracking {
            _ = preferences.isEnabled(.ai)
        } onChange: { [weak self] in
            Task { @MainActor in self?.syncHotKey() }
        }
        guard preferences.isEnabled(.ai) else { hotKey = nil; reset(); return }
        guard hotKey == nil else { return }
        hotKey = HotKey(keyCode: HotKey.keyA, modifiers: HotKey.controlOption) { [weak self] in
            guard let self else { return }
            attach(SelectedText.current())
            model.show(.ai)
        }
    }
}
