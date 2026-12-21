import Foundation
import Testing
@testable import Sodalite

struct ChangelogParagraphsTests {
    @Test func shortTextStaysOneParagraph() {
        let text = "One sentence. Another one."
        #expect(ChangelogParagraphs.split(text, budget: 100) == [text])
    }

    @Test func longTextSplitsAtSentenceEndsWithinBudget() {
        let sentence = "This sentence is about forty characters. "
        let text = String(repeating: sentence, count: 10).trimmingCharacters(in: .whitespaces)
        let parts = ChangelogParagraphs.split(text, budget: 130)

        #expect(parts.count == 4)
        #expect(parts.allSatisfy { ChangelogParagraphs.weight($0) <= 130 })
        #expect(parts.allSatisfy { $0.hasSuffix(".") && !$0.hasPrefix(" ") })
        #expect(parts.joined(separator: " ") == text)
    }

    @Test func sentenceLongerThanBudgetIsKeptWhole() {
        let long = String(repeating: "word ", count: 40) + "end."
        let parts = ChangelogParagraphs.split(long + " Short one.", budget: 50)
        #expect(parts == [long, "Short one."])
    }

    @Test func blankLineStartsANewParagraph() {
        #expect(ChangelogParagraphs.split("One topic. More of it.\n\nAnother topic.", budget: 100)
            == ["One topic. More of it.", "Another topic."])
    }

    @Test func cjkCountsDouble() {
        #expect(ChangelogParagraphs.weight("abc") == 3)
        #expect(ChangelogParagraphs.weight("字幕") == 4)
    }

    @Test func everyShippedDescriptionKeepsItsText() {
        for entry in Changelog.entries {
            for highlight in entry.highlights {
                guard let description = highlight.description else { continue }
                let text = String(localized: description)
                let parts = ChangelogParagraphs.split(text)
                #expect(parts.joined(separator: " ").filter { !$0.isWhitespace }
                    == text.filter { !$0.isWhitespace })
            }
        }
    }
}
