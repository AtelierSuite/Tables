import SwiftUI
import TablesEngine

private func columnLabel(_ column: Int, headerRow: Int, in sheet: Worksheet) -> String {
    let text = CellFormatter.displayText(for: sheet[CellAddress(row: headerRow, column: column)])
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? String(format: String(localized: "Sort.ColumnName"), CellAddress.columnName(column)) : text
}

/// Splits the text in the selection's first column into the columns beside it.
struct TextToColumnsPanel: View {
    private enum Choice: String, CaseIterable, Identifiable {
        case comma, semicolon, tab, space, other

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .comma: "TextToColumns.Comma"
            case .semicolon: "TextToColumns.Semicolon"
            case .tab: "TextToColumns.Tab"
            case .space: "TextToColumns.Space"
            case .other: "TextToColumns.Other"
            }
        }
    }

    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var choice = Choice.comma
    @State private var custom = ""
    @State private var mergesRepeats = false
    @State private var outcome: String?

    private var delimiter: TextSplitDelimiter {
        switch choice {
        case .comma: .comma
        case .semicolon: .semicolon
        case .tab: .tab
        case .space: .space
        case .other: .other(custom)
        }
    }

    /// The first text in the column, as it would be split.
    private var preview: [String] {
        let sheet = state.activeSheet(in: workbook)
        let box = state.selection.normalized
        for row in box.rowRange.prefix(200) {
            let cell = sheet[CellAddress(row: row, column: box.start.column)]
            if cell.formula == nil, case .text(let text) = cell.value {
                return Worksheet.pieces(of: text, splitBy: delimiter, mergingRepeats: mergesRepeats)
            }
        }
        return []
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Sort.Range", value: CellRange(
                    start: state.selection.normalized.start,
                    end: CellAddress(row: state.selection.normalized.end.row, column: state.selection.normalized.start.column)
                ).a1)
                Picker("TextToColumns.Delimiter", selection: $choice) {
                    ForEach(Choice.allCases) { choice in Text(choice.title).tag(choice) }
                }
                if choice == .other {
                    TextField("TextToColumns.Delimiter", text: $custom)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("textToColumns.custom")
                }
                Toggle("TextToColumns.MergeRepeats", isOn: $mergesRepeats)
            }
            if preview.count > 1 {
                Section("CellRules.Preview") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(preview.enumerated()), id: \.offset) { _, piece in
                                Text(piece.isEmpty ? " " : piece)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            Section {
                Button("TextToColumns.Split") {
                    outcome = state.splitTextToColumns(by: delimiter, mergingRepeats: mergesRepeats, in: &workbook)
                }
                .disabled(choice == .other && custom.isEmpty)
                .accessibilityIdentifier("textToColumns.apply")
            } footer: {
                if let outcome { Text(outcome).accessibilityIdentifier("textToColumns.outcome") }
            }
        }
        .formStyle(.grouped)
    }
}

/// Adds a total under each run of a value in one column of the data around the selection.
struct SubtotalsPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var range = CellRange(CellAddress(row: 0, column: 0))
    @State private var groupColumn = 0
    @State private var function = SummaryFunction.sum
    @State private var columns: Set<Int> = []
    @State private var outcome: String?

    private var sheet: Worksheet { state.activeSheet(in: workbook) }

    var body: some View {
        Form {
            Section {
                LabeledContent("Sort.Range", value: range.a1)
                Picker("Subtotals.GroupBy", selection: $groupColumn) {
                    ForEach(Array(range.columnRange), id: \.self) { column in
                        Text(columnLabel(column, headerRow: range.start.row, in: sheet)).tag(column)
                    }
                }
                Picker("Summary.Function", selection: $function) {
                    ForEach(SummaryFunction.allCases, id: \.self) { function in Text(function.title).tag(function) }
                }
            }
            Section("Subtotals.Columns") {
                ForEach(Array(range.columnRange).filter { $0 != groupColumn }, id: \.self) { column in
                    Toggle(columnLabel(column, headerRow: range.start.row, in: sheet), isOn: Binding {
                        columns.contains(column)
                    } set: { isOn in
                        if isOn { columns.insert(column) } else { columns.remove(column) }
                    })
                }
            }
            Section {
                Button("Subtotals.Add") {
                    outcome = state.addSubtotals(
                        in: range, atEachChangeIn: groupColumn, function: function,
                        columns: columns.subtracting([groupColumn]).sorted(), in: &workbook)
                    load()
                }
                .disabled(columns.subtracting([groupColumn]).isEmpty || range.rowRange.count < 2)
                .accessibilityIdentifier("subtotals.apply")
            } footer: {
                if let outcome { Text(outcome).accessibilityIdentifier("subtotals.outcome") }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private func load() {
        range = state.dataRange(in: workbook).range
        groupColumn = range.start.column
        // The last column is the one most often totalled.
        columns = range.start.column < range.end.column ? [range.end.column] : []
    }
}

/// Sums up several ranges into one block of values.
struct ConsolidatePanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var function = SummaryFunction.sum
    @State private var destination = ""
    @State private var usesTopRow = true
    @State private var usesLeftColumn = true
    @State private var outcome: String?

    var body: some View {
        Form {
            Section("Consolidate.Sources") {
                TextField("Consolidate.Sources", text: $state.consolidateSources, axis: .vertical)
                    .lineLimit(2...6)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("consolidate.sources")
                Button("Consolidate.AddSelection") {
                    let reference = state.selectionReference(in: workbook)
                    let lines = state.consolidateSources.split(whereSeparator: \.isNewline).map(String.init)
                    if !lines.contains(reference) {
                        state.consolidateSources = (lines + [reference]).joined(separator: "\n")
                    }
                }
                .accessibilityIdentifier("consolidate.addSelection")
            }
            Section {
                Picker("Summary.Function", selection: $function) {
                    ForEach(SummaryFunction.allCases, id: \.self) { function in Text(function.title).tag(function) }
                }
                Toggle("Consolidate.TopRow", isOn: $usesTopRow)
                Toggle("Consolidate.LeftColumn", isOn: $usesLeftColumn)
                LabeledContent("Consolidate.Destination") {
                    TextField("Consolidate.Destination", text: $destination)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("consolidate.destination")
                }
            }
            Section {
                Button("Panel.Consolidate.Title") {
                    outcome = state.consolidate(
                        state.consolidateSources, function: function, into: destination,
                        usesTopRow: usesTopRow, usesLeftColumn: usesLeftColumn, in: &workbook)
                }
                .disabled(state.consolidateSources.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || destination.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("consolidate.apply")
            } footer: {
                if let outcome { Text(outcome).accessibilityIdentifier("consolidate.outcome") }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if destination.isEmpty { destination = state.selectionReference(in: workbook) }
        }
    }
}

/// Makes the selection a What-If data table.
struct DataTablePanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var rowInput = ""
    @State private var columnInput = ""
    @State private var hasFailed = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Sort.Range", value: state.selection.normalized.a1)
                field("DataTable.RowInput", text: $rowInput, identifier: "dataTable.rowInput")
                field("DataTable.ColumnInput", text: $columnInput, identifier: "dataTable.columnInput")
            } footer: {
                Text("DataTable.Footer")
            }
            Section {
                Button("DataTable.Create") {
                    hasFailed = !state.addDataTable(rowInput: rowInput, columnInput: columnInput, in: &workbook)
                    if !hasFailed { state.presentedPanel = nil }
                }
                .disabled(rowInput.trimmingCharacters(in: .whitespaces).isEmpty
                    && columnInput.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("dataTable.apply")
            } footer: {
                if hasFailed { Text("DataTable.Failed").accessibilityIdentifier("dataTable.outcome") }
            }
        }
        .formStyle(.grouped)
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        LabeledContent(title) {
            TextField("A1", text: text)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
        }
    }
}

/// The active sheet's scenarios: saving the selection as one, showing one, removing one.
struct ScenariosPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var name = ""
    @State private var hasFailed = false

    private var scenarios: [Scenario] { state.activeSheet(in: workbook).scenarios }

    var body: some View {
        Form {
            Section {
                ForEach(scenarios, id: \.name) { scenario in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(scenario.name)
                            Text(scenario.values.map(\.address.a1).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Scenarios.Show") { state.showScenario(named: scenario.name, in: &workbook) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("scenario.show.\(scenario.name)")
                        Button(role: .destructive) {
                            workbook.sheets[state.activeIndex(in: workbook)].removeScenario(named: scenario.name)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Scenarios.Remove")
                    }
                }
            } footer: {
                if scenarios.isEmpty { Text("Scenarios.Empty") }
            }
            Section {
                LabeledContent("Sort.Range", value: state.selection.normalized.a1)
                TextField("Scenarios.Name", text: $name)
                    .accessibilityIdentifier("scenario.name")
                Button("Scenarios.Save") {
                    hasFailed = !state.saveScenario(named: name, in: &workbook)
                    if !hasFailed { name = "" }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("scenario.save")
            } footer: {
                if hasFailed { Text("Scenarios.Failed").accessibilityIdentifier("scenario.outcome") }
            }
        }
        .formStyle(.grouped)
    }
}
