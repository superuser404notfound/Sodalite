import NaturalLanguage
import SwiftUI

/// Splits a highlight's description into paragraphs that each fit one focus stop.
///
/// The focus engine moves a whole card per press. A card taller than about half the screen
/// scrolled past its middle on Apple TV, so the text in between was never on screen long
/// enough to read (1.1.0's picture entry runs 1615 characters).
enum ChangelogParagraphs {
    /// About ten lines of tvOS body text in the modal's column.
    static let stopBudget = 480

    /// A blank line in the text always starts a new paragraph, so an unrelated topic gets its own.
    static func split(_ text: String, budget: Int = stopBudget) -> [String] {
        let blocks = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard blocks.count > 1 else { return splitBySentence(text, budget: budget) }
        return blocks.flatMap { splitBySentence($0, budget: budget) }
    }

    private static func splitBySentence(_ text: String, budget: Int) -> [String] {
        guard weight(text) > budget else { return [text] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            sentences.append(String(text[range]))
            return true
        }

        var chunks: [String] = []
        var current = ""
        for sentence in sentences {
            if !current.isEmpty, weight(current) + weight(sentence) > budget {
                chunks.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            }
            current += sentence
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { chunks.append(tail) }
        return chunks.isEmpty ? [text] : chunks
    }

    /// CJK glyphs are full width, so they count twice against the budget.
    static func weight(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) }
    }
}

/// One highlight card, shared by the What's New modal and the Settings list.
struct ChangelogHighlightRow: View {
    enum Style {
        case modal
        case list
    }

    let highlight: ChangelogHighlight
    let style: Style
    /// The modal's focus scope, set on the row that should take focus first.
    let defaultFocusScope: Namespace.ID?
    private let paragraphs: [String]

    // @FocusState not @Environment(\.isFocused): latter doesn't propagate into a plain .focusable() View on tvOS.
    @FocusState private var focusedStop: Int?

    init(highlight: ChangelogHighlight, style: Style, defaultFocusScope: Namespace.ID? = nil) {
        self.highlight = highlight
        self.style = style
        self.defaultFocusScope = defaultFocusScope
        self.paragraphs = highlight.description
            .map { ChangelogParagraphs.split(String(localized: $0)) } ?? []
    }

    private var isFocused: Bool { focusedStop != nil }

    var body: some View {
        HStack(alignment: .top, spacing: style == .modal ? 24 : 20) {
            iconBubble

            VStack(alignment: .leading, spacing: style == .modal ? 14 : 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(highlight.title)
                        .font(style == .modal ? .title3 : .body)
                        .fontWeight(.semibold)
                    if let first = paragraphs.first {
                        paragraph(first)
                    }
                }
                .focusStop(0, $focusedStop)
                .prefersDefaultFocus(in: defaultFocusScope)

                // Each further paragraph is its own focus stop, so a long entry scrolls a
                // paragraph per press instead of jumping past its middle.
                ForEach(Array(paragraphs.enumerated()).dropFirst(), id: \.offset) { index, text in
                    paragraph(text)
                        .focusStop(index, $focusedStop)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(style == .modal ? 20 : 16)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(isFocused ? Color.Theme.focusFill : .white.opacity(0.05))
        )
        // Same SettingsTileButtonStyle accent-tint stroke + lift, for the whole card while any of its stops has focus.
        .focusStroke(cornerRadius: cornerRadius, isFocused: isFocused)
        .focusResponse(.tile, isFocused: isFocused)
    }

    private var cornerRadius: CGFloat { style == .modal ? 16 : 14 }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(style == .modal ? .body : .caption)
            .foregroundStyle(.secondary)
            // A long first stop otherwise lost its last line to "..." beside the title.
            .fixedSize(horizontal: false, vertical: true)
    }

    private var iconBubble: some View {
        ZStack {
            Circle()
                .fill(tintForKind.opacity(0.18))
            Image(systemName: highlight.systemImage)
                .font(style == .modal ? .title2 : .title3)
                .foregroundStyle(tintForKind)
        }
        .frame(width: style == .modal ? 60 : 50, height: style == .modal ? 60 : 50)
    }

    private var tintForKind: Color {
        // Fixed status colours, not the user's accent: these are status indicators, not brand surfaces.
        switch highlight.kind {
        case .new: return .blue
        case .improve: return .green
        case .fix: return .orange
        }
    }
}

private extension View {
    /// Focusable so the tvOS focus engine has a scroll anchor; without it a long changelog can't be scrolled.
    func focusStop(_ index: Int, _ binding: FocusState<Int?>.Binding) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .focusableSurface()
            .focused(binding, equals: index)
    }

    @ViewBuilder
    func prefersDefaultFocus(in scope: Namespace.ID?) -> some View {
        if let scope {
            prefersDefaultFocusCompat(true, in: scope)
        } else {
            self
        }
    }
}
