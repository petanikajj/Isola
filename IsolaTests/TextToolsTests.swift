import Carbon.HIToolbox
import Testing
@testable import Isola

@MainActor
struct TextToolsTests {
    @Test func cleanDefinitionCollapsesWhitespaceAndCaps() {
        #expect(TranslateService.cleanDefinition("  a \n\n b\t c  ") == "a b c")
        let long = TranslateService.cleanDefinition(String(repeating: "word ", count: 400))
        #expect(long.count <= 601 && long.hasSuffix("…"))
    }

    @Test func needsTranslationComparesLanguageCodes() {
        #expect(!TranslateService.needsTranslation(source: "en", target: "en"))
        #expect(!TranslateService.needsTranslation(source: "en", target: "en-US"))
        #expect(!TranslateService.needsTranslation(source: "zh-Hans", target: "zh"))
        #expect(TranslateService.needsTranslation(source: "de", target: "en"))
        #expect(TranslateService.needsTranslation(source: nil, target: "en"))
    }

    @Test func buildPrompt() {
        #expect(AIService.buildPrompt(question: "  hi ", attached: nil) == "hi")
        #expect(AIService.buildPrompt(question: "hi", attached: "  ") == "hi")
        #expect(AIService.buildPrompt(question: "why?", attached: "abc") == "Text:\nabc\n\nQuestion: why?")
        #expect(AIService.buildPrompt(question: "", attached: "abc") == "Text:\nabc\n\nQuestion: Summarize this in 2-3 sentences.")
        #expect(AIService.buildPrompt(question: "", attached: nil) == "")
    }

    @Test func hotKeyConstantsMatchCarbon() {
        #expect(HotKey.keyD == 2 && HotKey.keyA == 0)
        #expect(HotKey.controlOption == UInt32(controlKey) | UInt32(optionKey))
        #expect(HotKey.controlOption == 0x1800)
    }
}
