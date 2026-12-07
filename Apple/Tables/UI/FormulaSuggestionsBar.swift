import SwiftUI
import TablesEngine

/// While a formula is typed, a strip over the formula bar: the functions and
/// defined names that finish the word at its end, or the arguments of the
/// function being written, and a button for F4.
struct FormulaSuggestionsBar: View {
    let workbook: Workbook
    @Bindable var state: EditorState

    var body: some View {
        if state.isEnteringFormula {
            let suggestions = state.formulaSuggestions(in: workbook)
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if suggestions.isEmpty, let hint = state.formulaHint() {
                            (Text(hint.before) + Text(hint.current).bold().foregroundStyle(.primary) + Text(hint.after))
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.vertical, 7)
                                .accessibilityIdentifier("formulaHint")
                        }
                        ForEach(suggestions) { suggestion in
                            chip(suggestion)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }
                Button {
                    state.cycleLastReference()
                } label: {
                    Text(verbatim: "$A$1")
                        .font(.callout.monospaced().weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.fill.tertiary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mac.Menu.ToggleAbsoluteReference")
                .accessibilityIdentifier("toggleAbsoluteReference")
                .padding(.trailing, 16)
            }
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private func chip(_ suggestion: FormulaSuggestion) -> some View {
        Button {
            state.accept(suggestion)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: suggestion.kind == .name ? "character.textbox" : "function")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(suggestion.kind == .name ? Color.accentColor : .secondary)
                Text(suggestion.text)
                    .font(.callout.monospaced())
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.fill.tertiary, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(suggestion.text)
        .accessibilityHint(suggestion.detail)
        .accessibilityIdentifier("suggestion.\(suggestion.text)")
    }
}
