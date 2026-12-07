import SwiftUI
import TablesEngine

/// Finds the input that brings a formula to a wanted value.
struct GoalSeekPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var formulaCell = ""
    @State private var target = ""
    @State private var inputCell = ""
    @State private var outcome: (isFound: Bool, message: String)?

    var body: some View {
        Form {
            Section {
                reference("GoalSeek.SetCell", text: $formulaCell, identifier: "goalSeek.setCell")
                LabeledContent("GoalSeek.ToValue") {
                    TextField("GoalSeek.ToValue", text: $target)
                        .multilineTextAlignment(.trailing)
                        .labelsHidden()
                    #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                    #endif
                        .accessibilityIdentifier("goalSeek.toValue")
                }
                reference("GoalSeek.ByChanging", text: $inputCell, identifier: "goalSeek.byChanging")
            }
            Section {
                Button("GoalSeek.Seek") {
                    outcome = state.goalSeek(setting: formulaCell, to: target, changing: inputCell, in: &workbook)
                }
                .disabled(formulaCell.isEmpty || target.isEmpty || inputCell.isEmpty)
                .accessibilityIdentifier("goalSeek.seek")
            } footer: {
                if let outcome {
                    Label(outcome.message, systemImage: outcome.isFound ? "checkmark.circle" : "exclamationmark.triangle")
                        .accessibilityIdentifier("goalSeek.outcome")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            (formulaCell, inputCell) = state.goalSeekDefaults(in: workbook)
        }
    }

    private func reference(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: Text(verbatim: "A1"))
                .multilineTextAlignment(.trailing)
                .labelsHidden()
                .autocorrectionDisabled()
            #if os(iOS)
                .textInputAutocapitalization(.characters)
            #endif
                .accessibilityIdentifier(identifier)
        }
    }
}
