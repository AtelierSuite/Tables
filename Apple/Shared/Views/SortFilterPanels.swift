import SwiftUI
import TablesEngine

/// What a column of the data is called in the panels: its heading, or its
/// letter where it has none.
@MainActor
private func columnTitle(_ column: Int, headerRow: Int?, in sheet: Worksheet) -> String {
    if let headerRow {
        let text = CellFormatter.displayText(for: sheet[CellAddress(row: headerRow, column: column)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
    }
    return String(format: String(localized: "Sort.ColumnName"), CellAddress.columnName(column))
}

extension [SortKey] {
    /// The level at `index`, or a plain one in place of a level just removed:
    /// its row is still on screen, and still asks, until the list is redrawn.
    subscript(level index: Int) -> SortKey {
        get { indices.contains(index) ? self[index] : SortKey(column: 0) }
        set { if indices.contains(index) { self[index] = newValue } }
    }
}

/// Sorts the data around the selection by one or more of its columns, or
/// its columns by one or more of its rows.
struct SortPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var range = CellRange(CellAddress(row: 0, column: 0))
    @State private var hasHeader = false
    @State private var isLeftToRight = false
    @State private var levels: [SortKey] = []
    /// What is typed for each level's custom list, kept as typed.
    @State private var listTexts: [Int: String] = [:]

    private var sheet: Worksheet { state.activeSheet(in: workbook) }

    /// The rows or columns a level can go by.
    private var lines: [Int] { Array(isLeftToRight ? range.rowRange : range.columnRange) }

    private func lineTitle(_ line: Int) -> String {
        if isLeftToRight { return String(format: String(localized: "Sort.RowName"), String(line + 1)) }
        return columnTitle(line, headerRow: hasHeader ? range.start.row : nil, in: sheet)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Sort.Range", value: range.a1)
                if !isLeftToRight { Toggle("Sort.HasHeader", isOn: $hasHeader) }
                Toggle("Sort.LeftToRight", isOn: Binding {
                    isLeftToRight
                } set: { value in
                    isLeftToRight = value
                    resetLevels()
                })
                .accessibilityIdentifier("sort.leftToRight")
            }
            ForEach(levels.indices, id: \.self) { index in
                Section(index == 0 ? "Sort.SortBy" : "Sort.ThenBy") {
                    Picker(isLeftToRight ? "Sort.Row" : "Sort.Column", selection: line(index)) {
                        ForEach(lines, id: \.self) { line in Text(lineTitle(line)).tag(line) }
                    }
                    Picker("Sort.SortOn", selection: sortOn(index)) {
                        ForEach(SortOnKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    orderControls(index)
                    if levels.count > 1 {
                        Button("Sort.RemoveLevel", role: .destructive) {
                            if levels.indices.contains(index) { levels.remove(at: index) }
                            listTexts = [:]
                        }
                    }
                }
            }
            Section {
                Button("Sort.AddLevel") {
                    let used = Set(levels.map(\.column))
                    levels.append(SortKey(column: lines.first { !used.contains($0) } ?? lines[0]))
                }
                .disabled(levels.count >= lines.count)
                Button("Sort.Apply") {
                    // Closed first, so the Mac's popover goes with the edit that sorts.
                    state.presentedPanel = nil
                    state.sort(range, by: levels, hasHeader: hasHeader, isLeftToRight: isLeftToRight, in: &workbook)
                }
                .disabled(!canSort)
                .accessibilityIdentifier("sort.apply")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private var canSort: Bool {
        guard !levels.isEmpty else { return false }
        if levels.contains(where: { if case .customList(let list) = $0.order { list.isEmpty } else { false } }) {
            return false
        }
        return isLeftToRight ? range.columnRange.count >= 2 : range.rowRange.count >= (hasHeader ? 3 : 2)
    }

    // MARK: Levels

    private func colors(_ index: Int, text: Bool) -> [String?] {
        var body = range.normalized
        if hasHeader, !isLeftToRight, body.start.row < body.end.row { body.start.row += 1 }
        return sheet.sortColors(ofLine: levels[level: index].column, in: body, isLeftToRight: isLeftToRight, text: text)
    }

    /// The row or column a level goes by; a colour chosen in the last one is not carried to the next.
    private func line(_ index: Int) -> Binding<Int> {
        Binding {
            levels[level: index].column
        } set: { line in
            levels[level: index].column = line
            let kind = SortOnKind(levels[level: index].order)
            if kind == .cellColor || kind == .fontColor {
                levels[level: index].order = kind.order(colors: colors(index, text: kind == .fontColor))
            }
        }
    }

    private func sortOn(_ index: Int) -> Binding<SortOnKind> {
        Binding {
            SortOnKind(levels[level: index].order)
        } set: { kind in
            levels[level: index].order = kind.order(colors: colors(index, text: kind == .fontColor))
            listTexts[index] = nil
        }
    }

    @ViewBuilder
    private func orderControls(_ index: Int) -> some View {
        switch levels[level: index].order {
        case .value:
            directionPicker(index, first: "Sort.Order.Ascending", second: "Sort.Order.Descending")
        case .customList(let list):
            TextField("Sort.List", text: listText(index, list), prompt: Text("Sort.List.Prompt"))
                .accessibilityIdentifier("sort.list")
            Menu("Sort.List.Presets") {
                ForEach(SortKey.presetLists, id: \.self) { preset in
                    Button(preset.prefix(3).joined(separator: ", ") + "…") {
                        levels[level: index].order = .customList(preset)
                        listTexts[index] = nil
                    }
                }
            }
            directionPicker(index, first: "Sort.Order.Ascending", second: "Sort.Order.Descending")
        case .cellColor(let color):
            colorPicker(index, selected: color, text: false)
        case .fontColor(let color):
            colorPicker(index, selected: color, text: true)
        }
    }

    private func directionPicker(_ index: Int, first: LocalizedStringKey, second: LocalizedStringKey) -> some View {
        Picker("Sort.Order", selection: Binding {
            levels[level: index].isAscending
        } set: { isAscending in
            levels[level: index].isAscending = isAscending
        }) {
            Text(first).tag(true)
            Text(second).tag(false)
        }
        .pickerStyle(.segmented)
    }

    private func listText(_ index: Int, _ list: [String]) -> Binding<String> {
        Binding {
            listTexts[index] ?? list.joined(separator: ", ")
        } set: { text in
            listTexts[index] = text
            levels[level: index].order = .customList(SortKey.listItems(from: text))
        }
    }

    @ViewBuilder
    private func colorPicker(_ index: Int, selected: String?, text: Bool) -> some View {
        Picker("Sort.Color", selection: Binding {
            selected?.uppercased()
        } set: { color in
            levels[level: index].order = text ? .fontColor(color) : .cellColor(color)
        }) {
            ForEach(colors(index, text: text), id: \.self) { color in
                if let color, let swatch = Color(argbHex: color) {
                    Label {
                        Text(verbatim: "#" + color.suffix(6))
                    } icon: {
                        Image(systemName: "square.fill").foregroundStyle(swatch)
                    }
                    .tag(color as String?)
                } else {
                    Text("Sort.Color.None").tag(color)
                }
            }
        }
        if isLeftToRight {
            directionPicker(index, first: "Sort.Color.OnLeft", second: "Sort.Color.OnRight")
        } else {
            directionPicker(index, first: "Sort.Color.OnTop", second: "Sort.Color.OnBottom")
        }
    }

    /// Starts from the data around the selection, and from the sort the
    /// sheet remembers when it was of the same cells.
    private func load() {
        (range, hasHeader) = state.dataRange(in: workbook)
        let body = hasHeader ? range.rowRange.dropFirst() : range.rowRange[...]
        if let remembered = sheet.sortState, remembered.range.columnRange == range.columnRange {
            if remembered.isLeftToRight, remembered.range.rowRange == range.rowRange {
                isLeftToRight = true
                levels = remembered.keys
                return
            }
            if !remembered.isLeftToRight, remembered.range.rowRange.lowerBound == body.first,
               remembered.range.rowRange.upperBound == body.last {
                levels = remembered.keys
                return
            }
        }
        resetLevels()
    }

    /// One level, by the selected cell's column, or its row from left to right.
    private func resetLevels() {
        let selected = isLeftToRight ? state.selectedAddress.row : state.selectedAddress.column
        levels = [SortKey(column: min(max(selected, lines.first ?? 0), lines.last ?? 0))]
        listTexts = [:]
    }
}

/// Removes the rows of the data around the selection that repeat an earlier
/// row in the columns chosen.
struct RemoveDuplicatesPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var range = CellRange(CellAddress(row: 0, column: 0))
    @State private var hasHeader = false
    @State private var columns: Set<Int> = []
    @State private var outcome: String?

    private var sheet: Worksheet { state.activeSheet(in: workbook) }

    var body: some View {
        Form {
            Section {
                LabeledContent("Sort.Range", value: range.a1)
                Toggle("Sort.HasHeader", isOn: $hasHeader)
            }
            Section("RemoveDuplicates.Columns") {
                ForEach(Array(range.columnRange), id: \.self) { column in
                    Toggle(columnTitle(column, headerRow: hasHeader ? range.start.row : nil, in: sheet), isOn: Binding {
                        columns.contains(column)
                    } set: { isOn in
                        if isOn { columns.insert(column) } else { columns.remove(column) }
                    })
                }
            }
            Section {
                Button("Panel.RemoveDuplicates.Title") {
                    outcome = state.removeDuplicates(
                        in: range, comparing: columns.sorted(), hasHeader: hasHeader, in: &workbook)
                    load()
                }
                .disabled(columns.isEmpty || range.rowRange.count < (hasHeader ? 3 : 2))
                .accessibilityIdentifier("removeDuplicates.apply")
            } footer: {
                if let outcome { Text(outcome).accessibilityIdentifier("removeDuplicates.outcome") }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private func load() {
        (range, hasHeader) = state.dataRange(in: workbook)
        columns = Set(range.columnRange)
    }
}

/// The sheet's filter, a column at a time: the values it shows, or a
/// condition they must meet.
struct FilterPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var search = ""
    @State private var kind = FilterConditionKind.equals
    @State private var conditionValue = ""
    @State private var secondKind = FilterConditionKind.equals
    @State private var secondValue = ""
    @State private var join = Join.single

    private enum Join { case single, and, or }

    /// How many values the list shows at once; the search narrows a longer one.
    private static let valueLimit = 500

    private var sheet: Worksheet { state.activeSheet(in: workbook) }

    var body: some View {
        Form {
            if let filter = sheet.filter(at: state.selectedAddress) {
                let column = column(in: filter)
                columnSection(column, in: filter)
                valuesSection(column)
                if !state.isNumbersDocument {
                    conditionSection(column)
                    colorSection(column, in: filter)
                }
                Section {
                    Button("Filter.ClearColumn") { state.setFilter(nil, forColumn: column, in: &workbook) }
                        .disabled(sheet.filterCriterion(forColumn: column, at: state.selectedAddress) == nil)
                    Button("Filter.ClearAll") { state.clearFilters(in: &workbook) }
                        .disabled(!filter.isFiltering)
                    Button("Filter.Remove", role: .destructive) { state.toggleAutoFilter(in: &workbook) }
                }
            } else {
                Section {
                    Text("Filter.None.Message").foregroundStyle(.secondary)
                    Button("Filter.Add") { state.toggleAutoFilter(in: &workbook) }
                        .accessibilityIdentifier("filter.add")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadCondition)
        .onChange(of: state.filterColumn ?? state.selectedAddress.column) {
            search = ""
            loadCondition()
        }
    }

    private func column(in filter: AutoFilter) -> Int {
        min(max(state.filterColumn ?? state.selectedAddress.column, filter.range.start.column), filter.range.end.column)
    }

    @ViewBuilder
    private func columnSection(_ column: Int, in filter: AutoFilter) -> some View {
        Section {
            Picker("Filter.Column", selection: Binding(get: { column }, set: { state.filterColumn = $0 })) {
                ForEach(Array(filter.range.columnRange), id: \.self) { column in
                    Text(columnTitle(column, headerRow: filter.range.start.row, in: sheet)).tag(column)
                }
            }
            Button("Sort.Ascending") { sort(column, ascending: true, in: filter) }
            Button("Sort.Descending") { sort(column, ascending: false, in: filter) }
        }
    }

    private func sort(_ column: Int, ascending: Bool, in filter: AutoFilter) {
        let hasHeader = !state.isNumbersDocument || (sheet.tableEdges?.headerRows ?? 0) > 0
        state.sort(filter.range, by: [SortKey(column: column, isAscending: ascending)], hasHeader: hasHeader, in: &workbook)
    }

    // MARK: Values

    @ViewBuilder
    private func valuesSection(_ column: Int) -> some View {
        let list = sheet.filterValues(forColumn: column, at: state.selectedAddress)
        let criterion = sheet.filterCriterion(forColumn: column, at: state.selectedAddress)
        let matches = search.isEmpty ? list.values : list.values.filter { $0.localizedCaseInsensitiveContains(search) }
        Section("Filter.Values") {
            if list.values.count > 12 {
                TextField("Filter.Search", text: $search)
            }
            Button("Filter.SelectAll") { state.setFilter(nil, forColumn: column, in: &workbook) }
                .disabled(criterion == nil)
            ForEach(matches.prefix(Self.valueLimit), id: \.self) { value in
                valueRow(value, isOn: isShown(value, by: criterion)) { toggle(value, column: column, list: list) }
            }
            if matches.count > Self.valueLimit {
                Text(String(format: String(localized: "Filter.MoreValues"), matches.count - Self.valueLimit))
                    .foregroundStyle(.secondary)
            }
            if list.hasBlanks, search.isEmpty {
                valueRow(String(localized: "Filter.Blanks"), isOn: isShown(nil, by: criterion)) {
                    toggle(nil, column: column, list: list)
                }
            }
        }
    }

    private func valueRow(_ title: String, isOn: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                Text(title).foregroundStyle(.primary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Whether the list shows a value ticked; nil stands for blank cells.
    private func isShown(_ value: String?, by criterion: AutoFilter.Criterion?) -> Bool {
        switch criterion {
        case nil: return true
        case .values(let values, let includesBlanks, _):
            guard let value else { return includesBlanks }
            return values.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        default: return false
        }
    }

    /// Ticks or unticks one value. Everything ticked is no filter at all;
    /// the last tick stays, since a list showing nothing is not a filter
    /// Excel can open.
    private func toggle(_ value: String?, column: Int, list: (values: [String], hasBlanks: Bool)) {
        let criterion = sheet.filterCriterion(forColumn: column, at: state.selectedAddress)
        var shown = Set(list.values.filter { isShown($0, by: criterion) }.map { $0.lowercased() })
        var blanks = list.hasBlanks && isShown(nil, by: criterion)
        if let value {
            if shown.remove(value.lowercased()) == nil { shown.insert(value.lowercased()) }
        } else {
            blanks.toggle()
        }
        guard !shown.isEmpty || blanks else { return }
        let kept = list.values.filter { shown.contains($0.lowercased()) }
        if kept.count == list.values.count, blanks == list.hasBlanks {
            state.setFilter(nil, forColumn: column, in: &workbook)
        } else {
            state.setFilter(.values(Set(kept), includesBlanks: blanks), forColumn: column, in: &workbook)
        }
    }

    // MARK: Colour

    @ViewBuilder
    private func colorSection(_ column: Int, in filter: AutoFilter) -> some View {
        let fills = colors(column, in: filter, text: false)
        let texts = colors(column, in: filter, text: true)
        if fills.count > 1 || texts.count > 1 {
            Section("Filter.Color") {
                if fills.count > 1 { colorMenu("Sort.SortOn.CellColor", fills, column: column, text: false) }
                if texts.count > 1 { colorMenu("Sort.SortOn.FontColor", texts, column: column, text: true) }
            }
        }
    }

    private func colors(_ column: Int, in filter: AutoFilter, text: Bool) -> [String?] {
        var body = filter.range.normalized
        guard body.start.row < body.end.row else { return [] }
        body.start.row += 1
        return sheet.sortColors(ofLine: column, in: body, isLeftToRight: false, text: text)
    }

    private func colorMenu(_ title: LocalizedStringKey, _ colors: [String?], column: Int, text: Bool) -> some View {
        Picker(title, selection: Binding<String?> {
            if case .color(let color, text, _) = sheet.filterCriterion(forColumn: column, at: state.selectedAddress) {
                return color?.uppercased() ?? Self.noColor
            }
            return nil
        } set: { choice in
            guard let choice else { return state.setFilter(nil, forColumn: column, in: &workbook) }
            state.setColorFilter(choice == Self.noColor ? nil : choice, isText: text, forColumn: column, in: &workbook)
        }) {
            Text("Filter.Color.Any").tag(String?.none)
            ForEach(colors, id: \.self) { color in
                if let color, let swatch = Color(argbHex: color) {
                    Label {
                        Text(verbatim: "#" + color.suffix(6))
                    } icon: {
                        Image(systemName: "square.fill").foregroundStyle(swatch)
                    }
                    .tag(color as String?)
                } else {
                    Text("Sort.Color.None").tag(Self.noColor as String?)
                }
            }
        }
        .accessibilityIdentifier(text ? "filter.color.text" : "filter.color.fill")
    }

    private static let noColor = "none"

    // MARK: Condition

    @ViewBuilder
    private func conditionSection(_ column: Int) -> some View {
        Section("Filter.Condition") {
            Picker("Filter.Condition.Kind", selection: $kind) {
                ForEach(FilterConditionKind.allCases) { kind in Text(kind.title).tag(kind) }
            }
            if kind.dynamicFilter == nil {
                TextField("Filter.Condition.Value", text: $conditionValue)
                    .onSubmit { applyCondition(column) }
                    .accessibilityIdentifier("filter.condition.value")
            }
            if kind.canCombine {
                Picker("Filter.Condition.Join", selection: $join) {
                    Text("Filter.Condition.Single").tag(Join.single)
                    Text("Filter.Condition.And").tag(Join.and)
                    Text("Filter.Condition.Or").tag(Join.or)
                }
                if join != .single {
                    Picker("Filter.Condition.Kind", selection: $secondKind) {
                        ForEach(FilterConditionKind.allCases.filter(\.canCombine)) { item in Text(item.title).tag(item) }
                    }
                    TextField("Filter.Condition.Value", text: $secondValue)
                        .onSubmit { applyCondition(column) }
                        .accessibilityIdentifier("filter.condition.secondValue")
                }
            }
            Button("Filter.Condition.Apply") { applyCondition(column) }
                .disabled(selectedCriterion == nil)
                .accessibilityIdentifier("filter.condition.apply")
        }
    }

    private var selectedCriterion: AutoFilter.Criterion? {
        let first = kind.criterion(for: conditionValue)
        guard join != .single, kind.canCombine else { return first }
        guard case .conditions(let left, nil, _) = first,
              case .conditions(let right, nil, _) = secondKind.criterion(for: secondValue) else { return nil }
        return .conditions(left, right, matchesBoth: join == .and)
    }

    private func applyCondition(_ column: Int) {
        guard let criterion = selectedCriterion else { return }
        state.setFilter(criterion, forColumn: column, in: &workbook)
    }

    /// Shows the column's condition, if it has one the panel offers.
    private func loadCondition() {
        join = .single
        (kind, conditionValue) = (.equals, "")
        (secondKind, secondValue) = (.equals, "")
        guard let filter = sheet.filter(at: state.selectedAddress) else { return }
        let criterion = sheet.filterCriterion(forColumn: column(in: filter), at: state.selectedAddress)
        if case .conditions(let left, let right?, let both) = criterion,
           let first = FilterConditionKind.described(.conditions(left)),
           let second = FilterConditionKind.described(.conditions(right)) {
            (kind, conditionValue) = first
            (secondKind, secondValue) = second
            join = both ? .and : .or
        } else if let shown = FilterConditionKind.described(criterion) {
            (kind, conditionValue) = shown
        }
    }
}
