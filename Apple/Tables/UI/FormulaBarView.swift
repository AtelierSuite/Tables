import SwiftUI
import TablesEngine

/// The address box plus formula field. It sits below the grid, within thumb
/// reach, and is sized for comfortable reading.
struct FormulaBarView: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var isFocused = false
    @State private var insertBreak: (() -> Void)?
    @State private var isGoingTo = false
    @AppStorage("selectionSummaryKind") private var summaryKind = SelectionSummary.Kind.sum
    @State private var goToText = ""

    private var activeSheet: Worksheet { state.activeSheet(in: workbook) }
    private var selectedCell: Cell { activeSheet[state.selectedAddress] }

    /// Formulas get a monospaced face; ordinary values do not.
    private var isShowingFormula: Bool {
        if state.editingAddress == nil, activeSheet.hidesFormula(at: state.selectedAddress) { return false }
        return state.editingAddress == nil ? selectedCell.formula != nil : state.editingText.hasPrefix("=")
    }

    private var displayedText: Binding<String> {
        Binding(
            get: { state.editingAddress == nil ? activeSheet.editableText(at: state.selectedAddress) : state.editingText },
            set: { newValue in
                if state.editingAddress == nil {
                    state.editingAddress = state.selectedAddress
                }
                state.editingText = newValue
            }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                goToText = ""
                isGoingTo = true
            } label: {
                Text(state.selection.a1)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .leading)
                    .lineLimit(1)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("addressBox")
            .accessibilityHint("GoTo.Title")
            .alert("GoTo.Title", isPresented: $isGoingTo) {
                TextField(state.selection.a1, text: $goToText)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("GoTo.Go") {
                    if state.editingAddress != nil { state.commitEditing(in: &workbook, then: nil) }
                    state.go(toPlace: goToText, in: workbook)
                }
                Button("Common.Cancel", role: .cancel) { /* The alert dismisses itself. */ }
            } message: {
                Text("GoTo.Message")
            }

            Divider().frame(height: 24)

            Image(systemName: "function")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isShowingFormula ? Color.accentColor : .secondary)

            if displayedText.wrappedValue.contains("\n") {
                MultilineCellEditor(
                    text: displayedText,
                    isFocused: $isFocused,
                    font: .systemFont(ofSize: 16),
                    accessibilityIdentifier: "formulaField",
                    maximumLines: 4,
                    onFocus: { view in
                        insertBreak = { [weak view] in
                            guard let view, let range = view.selectedTextRange else { return }
                            view.replace(range, withText: "\n")
                            state.editingText = view.text
                        }
                    },
                    isBeingReplaced: { state.editingAddress != nil && !state.editingText.contains("\n") },
                    onTab: { backwards in
                        state.commitEditing(in: &workbook, then: backwards ? .left : .right, keepingEditor: true)
                    }
                ) {
                    state.commitEditing(in: &workbook, keepingEditor: true)
                }
            } else {
                FormulaTextField(
                    text: displayedText,
                    isFocused: $isFocused,
                    placeholder: String(localized: "FormulaBar.Field.Placeholder"),
                    font: isShowingFormula
                        ? .monospacedSystemFont(ofSize: 16, weight: .regular)
                        : .systemFont(ofSize: 16),
                    accessibilityIdentifier: "formulaField",
                    isPlainInput: true,
                    onFocus: { field in
                        insertBreak = { [weak field] in
                            guard let field, let range = field.selectedTextRange else { return }
                            field.replace(range, withText: "\n")
                            state.editingText = field.text ?? ""
                        }
                    },
                    onTab: { backwards in
                        state.commitEditing(in: &workbook, then: backwards ? .left : .right, keepingEditor: true)
                    },
                    isBeingReplaced: { state.editingAddress != nil && state.editingText.contains("\n") }
                ) {
                    // A finished formula stays put so its result can be checked.
                    if state.isEnteringFormula {
                        state.commitEditing(in: &workbook, then: nil)
                        isFocused = false
                    } else {
                        state.commitEditing(in: &workbook, keepingEditor: true)
                    }
                }
            }

            if state.editingAddress != nil, !state.isEnteringFormula {
                Button {
                    if isFocused, let insertBreak { insertBreak() } else { state.editingText += "\n" }
                } label: {
                    Image(systemName: "arrow.turn.down.left").font(.system(size: 17, weight: .semibold))
                        .frame(width: 36, height: 40)
                        .contentShape(.rect)
                        .padding(.vertical, -8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("FormulaBar.LineBreak")
                .accessibilityIdentifier("lineBreak")
                .padding(.trailing, -8)
            }

            if state.editingAddress != nil {
                Button {
                    state.cancelEditing()
                    isFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 28))
                        .frame(width: 40, height: 40)
                        .contentShape(.rect)
                        .padding(.vertical, -8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("FormulaBar.DiscardEdit")
                .padding(.trailing, -8)

                Button {
                    state.commitEditing(in: &workbook, then: nil)
                    isFocused = false
                } label: {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 28))
                        .frame(width: 40, height: 40)
                        .contentShape(.rect)
                        .padding(.vertical, -8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("FormulaBar.AcceptEdit")
                // The tap area's slack would otherwise sit inside the bar's margin.
                .padding(.trailing, -6)
            } else if let summary = state.selectionSummary(in: workbook) {
                let kind = summary.kinds.contains(summaryKind) ? summaryKind : summary.kinds[0]
                Button {
                    let kinds = summary.kinds
                    summaryKind = kinds[((kinds.firstIndex(of: kind) ?? 0) + 1) % kinds.count]
                } label: {
                    Text(summary.text(kind))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.fill.tertiary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Status.Hint")
                .accessibilityIdentifier("selectionSummary")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.bar)
        .onChange(of: isFocused) { _, focused in
            state.isFormulaBarActive = focused
            if focused, state.editingAddress == nil {
                state.editingAddress = state.selectedAddress
                state.editingText = activeSheet.editableText(at: state.selectedAddress)
            }
        }
        // Pointing at cells appends references; keep the caret at the end so the
        // next character the user types lands after them.
        .onChange(of: state.pendingReferenceRange) { _, _ in
            guard state.isEnteringFormula, state.isFormulaBarActive else { return }
            isFocused = true
        }
    }
}
