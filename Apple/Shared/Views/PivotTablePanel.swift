import SwiftUI
import TablesEngine

/// A PivotTable's layout and filters: Rows, Columns, Values, Filters, Slicers,
/// and Totals. On iOS it updates the workbook live in a half-sheet; on macOS it
/// edits a copy and applies on Done.
struct PivotTablePanel: View {
    enum Outcome {
        case apply(PivotTable, slicers: [SlicerCache.ID: Set<Int>], newSlicers: [Int])
        case refresh
    }

    private let workbook: Workbook
    private let sourcePivot: PivotTable
    private let liveApply: ((Outcome) -> Void)?
    private let finish: (Outcome?) -> Void

    @State private var pivot: PivotTable
    @State private var selections: [SlicerCache.ID: Set<Int>]
    @State private var newSlicers: [Int] = []

    /// Modal initializer (used on macOS): applies on Done or Refresh.
    init(workbook: Workbook, pivot: PivotTable, finish: @escaping (Outcome?) -> Void) {
        self.workbook = workbook
        self.sourcePivot = pivot
        self.liveApply = nil
        self.finish = finish
        _pivot = State(initialValue: pivot)
        _selections = State(initialValue: Self.initialSelections(for: pivot, in: workbook))
    }

    /// Live initializer (used on iOS half-sheet): applies every edit immediately.
    init(
        workbook: Workbook, pivot: PivotTable,
        onLiveApply: @escaping (Outcome) -> Void, onDismiss: @escaping () -> Void
    ) {
        self.workbook = workbook
        self.sourcePivot = pivot
        self.liveApply = onLiveApply
        self.finish = { _ in onDismiss() }
        _pivot = State(initialValue: pivot)
        _selections = State(initialValue: Self.initialSelections(for: pivot, in: workbook))
    }

    private var isLive: Bool { liveApply != nil }
    private var cache: PivotCache? { workbook.pivotCache(pivot.cacheID) }
    private var itemLabels: [[String?]] { pivot.fields.indices.map { workbook.pivotItemLabels(of: pivot, field: $0) } }
    private var slicers: [SlicerCache] { workbook.slicerCaches(for: pivot) }
    private var slicerLabels: [SlicerCache.ID: [Int: String]] {
        Dictionary(uniqueKeysWithValues: slicers.map { ($0.id, workbook.slicerItemLabels(of: $0)) })
    }
    private var sliceable: [Int] { workbook.pivotFieldsWithoutSlicer(of: pivot) }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            NavigationStack {
                form.formStyle(.grouped)
            }
            Divider()
            HStack {
                Button("Pivot.Refresh") { finish(.refresh) }
                    .accessibilityIdentifier("pivotRefresh")
                Spacer()
                Button("PageSetup.Cancel", role: .cancel) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("PageSetup.Done") { finish(.apply(pivot, slicers: selections, newSlicers: newSlicers)) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("pivotDone")
            }
            .padding(12)
        }
        .frame(width: 460, height: 620)
        #else
        form
            .navigationTitle("Pivot.Title")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        triggerRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Pivot.Refresh")
                    .accessibilityIdentifier("pivotRefresh")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        finish(isLive ? nil : .apply(pivot, slicers: selections, newSlicers: newSlicers))
                    }
                    .accessibilityIdentifier("pivotDone")
                }
            }
            .onChange(of: sourcePivot) { _, updated in
                if isLive { pivot = updated }
            }
            .onChange(of: slicers) { _, updated in
                if isLive {
                    selections = Dictionary(uniqueKeysWithValues: updated.map { slicer in
                        (slicer.id, Set(slicer.items.filter(\.isSelected).map(\.sharedIndex)))
                    })
                }
            }
        #endif
    }

    private var form: some View {
        Form {
            areaSection(.rows, title: "Pivot.Area.Rows", idPrefix: "pivotRows")
            areaSection(.columns, title: "Pivot.Area.Columns", idPrefix: "pivotColumns")
            valuesSection
            areaSection(.filters, title: "Pivot.Area.Filters", idPrefix: "pivotFilters")
            slicersSection
            totalsSection
        }
    }

    // MARK: - Area sections (Rows, Columns, Filters)

    @ViewBuilder
    private func areaSection(_ area: PivotArea, title: LocalizedStringKey, idPrefix: String) -> some View {
        let fields = pivot.fields(in: area)
        let available = pivot.fields.indices.filter { !fields.contains($0) && cache?.formula(for: $0) == nil }
        Section(title) {
            ForEach(fields, id: \.self) { field in
                let labels = itemLabels.indices.contains(field) ? itemLabels[field] : []
                let hasItems = labels.contains { $0 != nil }
                Group {
                    if hasItems {
                        NavigationLink {
                            PivotFieldItemsView(
                                title: pivot.fields[field].name,
                                labels: labels,
                                isShown: { item in isShown(item: item, of: field) },
                                onRemove: { mutate { $0.remove(field: field) } }
                            )
                        } label: {
                            HStack {
                                Text(verbatim: pivot.fields[field].name)
                                Spacer()
                                if let badge = filterBadge(for: field, labels: labels) {
                                    Text(verbatim: badge)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Text(verbatim: pivot.fields[field].name)
                    }
                }
                .accessibilityIdentifier("\(idPrefix).\(field)")
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button("Pivot.RemoveField", role: .destructive) {
                        mutate { $0.remove(field: field) }
                    }
                }
            }
            if !available.isEmpty {
                Menu {
                    ForEach(available, id: \.self) { field in
                        Button(pivot.fields[field].name) {
                            mutate { $0.place(field: field, in: area) }
                        }
                    }
                } label: {
                    Label("Pivot.AddField", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("\(idPrefix).add")
            }
        }
    }

    // MARK: - Values section

    private func positionLabel(_ index: Int, axis: [Int]) -> String {
        var names = axis.compactMap { pivot.fields.indices.contains($0) ? pivot.fields[$0].name : nil }
        names.insert(String(localized: "Pivot.Area.Values"), at: min(index, names.count))
        return names.joined(separator: " → ")
    }

    private var valuesSection: some View {
        Section("Pivot.Area.Values") {
            if !pivot.dataFields.isEmpty {
                Toggle("Pivot.ValuesOnRows", isOn: Binding(
                    get: { pivot.valuesOnRows },
                    set: { value in mutate { $0.valuesOnRows = value } }
                ))
                .accessibilityIdentifier("pivotValuesOnRows")
                let axis = pivot.fields(in: pivot.valuesOnRows ? .rows : .columns)
                if !axis.isEmpty && (pivot.valuesOnRows || pivot.dataFields.count > 1) {
                    Picker("Pivot.ValuesPosition", selection: Binding(
                        get: { pivot.valuesPosition },
                        set: { value in mutate { $0.valuesPosition = value } }
                    )) {
                        ForEach(0...axis.count, id: \.self) { index in
                            Text(verbatim: positionLabel(index, axis: axis)).tag(index)
                        }
                    }
                    .accessibilityIdentifier("pivotValuesPosition")
                }
            }
            ForEach(pivot.dataFields.indices, id: \.self) { index in
                if pivot.dataFields.indices.contains(index) {
                    let data = pivot.dataFields[index]
                    NavigationLink {
                        PivotValueSettingsView(
                            title: data.name,
                            formula: cache?.formula(for: data.field),
                            aggregation: Binding(
                                get: {
                                    pivot.dataFields.indices.contains(index)
                                        ? pivot.dataFields[index].aggregation : data.aggregation
                                },
                                set: { agg in mutate { $0.setAggregation(agg, forValueAt: index) } }
                            ),
                            share: Binding(
                                get: { pivot.dataFields.indices.contains(index) ? pivot.dataFields[index].share : nil },
                                set: { share in
                                    mutate {
                                        if $0.dataFields.indices.contains(index) { $0.dataFields[index].share = share }
                                    }
                                }
                            ),
                            aggregations: aggregations(including: data.aggregation),
                            onRemove: { mutate { $0.remove(field: data.field, valueIndex: index) } }
                        )
                    } label: {
                        HStack {
                            Text(verbatim: data.name)
                            Spacer()
                            Text(verbatim: valueSummary(for: data))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("pivotValue.\(index)")
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("Pivot.RemoveField", role: .destructive) {
                            mutate { $0.remove(field: data.field, valueIndex: index) }
                        }
                    }
                }
            }
            Menu {
                ForEach(pivot.fields.indices, id: \.self) { field in
                    Button(pivot.fields[field].name) {
                        mutate { $0.place(field: field, in: .values, cache: cache) }
                    }
                }
            } label: {
                Label("Pivot.AddField", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("pivotValues.add")
        }
    }

    // MARK: - Slicers section

    @ViewBuilder
    private var slicersSection: some View {
        if !slicers.isEmpty || !newSlicers.isEmpty || !sliceable.isEmpty {
            Section("Pivot.Slicers") {
                ForEach(slicers) { slicer in
                    let title = slicer.captions.first ?? slicer.sourceName
                    NavigationLink {
                        PivotSlicerItemsView(
                            title: title,
                            items: slicer.items,
                            labels: slicerLabels[slicer.id] ?? [:],
                            isSelected: { sharedIndex in isSelected(sharedIndex, in: slicer.id) }
                        )
                    } label: {
                        HStack {
                            Text(verbatim: title)
                            Spacer()
                            slicerBadge(for: slicer)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("pivotSlicer.\(slicer.sourceName)")
                }
                ForEach(newSlicers, id: \.self) { field in
                    Text(verbatim: pivot.fields[field].name)
                }
                if !sliceable.isEmpty {
                    Menu {
                        ForEach(sliceable, id: \.self) { field in
                            if isLive {
                                Button(pivot.fields[field].name) {
                                    liveApply?(.apply(pivot, slicers: selections, newSlicers: [field]))
                                }
                            } else {
                                Toggle(isOn: isNewSlicer(field)) { Text(verbatim: pivot.fields[field].name) }
                            }
                        }
                    } label: {
                        Label("Pivot.AddSlicer", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("pivotAddSlicer")
                }
            }
        }
    }

    // MARK: - Totals section

    private var totalsSection: some View {
        Section("Pivot.Totals") {
            Toggle("Pivot.Totals.Rows", isOn: Binding(
                get: { pivot.showsRowGrandTotals },
                set: { value in mutate { $0.showsRowGrandTotals = value } }
            ))
            Toggle("Pivot.Totals.Columns", isOn: Binding(
                get: { pivot.showsColumnGrandTotals },
                set: { value in mutate { $0.showsColumnGrandTotals = value } }
            ))
        }
    }

    // MARK: - Helpers

    private func mutate(_ edit: (inout PivotTable) -> Void) {
        edit(&pivot)
        if let liveApply {
            liveApply(.apply(pivot, slicers: selections, newSlicers: []))
        }
    }

    private func triggerRefresh() {
        if let liveApply {
            liveApply(.refresh)
        } else {
            finish(.refresh)
        }
    }

    private static func initialSelections(for pivot: PivotTable, in workbook: Workbook) -> [SlicerCache.ID: Set<Int>] {
        Dictionary(uniqueKeysWithValues: workbook.slicerCaches(for: pivot).map { slicer in
            (slicer.id, Set(slicer.items.filter(\.isSelected).map(\.sharedIndex)))
        })
    }

    private func filterBadge(for field: Int, labels: [String?]) -> String? {
        let validIndices = labels.indices.filter { labels[$0] != nil }
        guard !validIndices.isEmpty else { return nil }
        let shownCount = validIndices.filter { isShown(item: $0, of: field).wrappedValue }.count
        guard shownCount < validIndices.count else { return nil }
        return "\(shownCount)/\(validIndices.count)"
    }

    private func slicerBadge(for slicer: SlicerCache) -> Text {
        let total = slicer.items.count
        let selected = selections[slicer.id]?.count ?? slicer.items.filter(\.isSelected).count
        if selected >= total {
            return Text("Pivot.Items.All")
        }
        return Text(verbatim: "\(selected)/\(total)")
    }

    private func valueSummary(for data: PivotDataField) -> String {
        let agg = Self.label(for: data.aggregation)
        if let share = data.share {
            return "\(agg) · \(share.label)"
        }
        return agg
    }

    private func aggregations(including current: PivotAggregation) -> [PivotAggregation] {
        PivotAggregation.common.contains(current) ? PivotAggregation.common : PivotAggregation.common + [current]
    }

    static func label(for aggregation: PivotAggregation) -> String {
        switch aggregation {
        case .sum: return String(localized: "Pivot.Aggregation.Sum")
        case .count: return String(localized: "Pivot.Aggregation.Count")
        case .average: return String(localized: "Pivot.Aggregation.Average")
        case .max: return String(localized: "Pivot.Aggregation.Max")
        case .min: return String(localized: "Pivot.Aggregation.Min")
        default: return aggregation.label
        }
    }

    private func isShown(item: Int, of field: Int) -> Binding<Bool> {
        Binding(
            get: {
                guard pivot.fields[field].items.indices.contains(item) else { return false }
                if let only = pivot.filters.first(where: { $0.field == field })?.selectedItem { return only == item }
                return !pivot.fields[field].items[item].isHidden
            },
            set: { shown in
                mutate { pivot in
                    guard pivot.fields[field].items.indices.contains(item) else { return }
                    for index in pivot.filters.indices where pivot.filters[index].field == field {
                        guard let only = pivot.filters[index].selectedItem else { continue }
                        for other in pivot.fields[field].items.indices {
                            pivot.fields[field].items[other].isHidden = other != only
                        }
                        pivot.filters[index].selectedItem = nil
                    }
                    pivot.fields[field].items[item].isHidden = !shown
                }
            })
    }

    private func isNewSlicer(_ field: Int) -> Binding<Bool> {
        Binding(
            get: { newSlicers.contains(field) },
            set: { added in
                newSlicers.removeAll { $0 == field }
                if added { newSlicers.append(field) }
            })
    }

    private func isSelected(_ item: Int, in slicer: SlicerCache.ID) -> Binding<Bool> {
        Binding(
            get: { selections[slicer]?.contains(item) == true },
            set: { selected in
                if selected { selections[slicer, default: []].insert(item) } else { selections[slicer]?.remove(item) }
                if let liveApply {
                    liveApply(.apply(pivot, slicers: selections, newSlicers: []))
                }
            })
    }
}

private struct PivotFieldItemsView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let labels: [String?]
    let isShown: (Int) -> Binding<Bool>
    let onRemove: () -> Void

    var body: some View {
        Form {
            Section("Pivot.Items") {
                ForEach(labels.indices, id: \.self) { item in
                    if let label = labels[item] {
                        Toggle(isOn: isShown(item)) { Text(verbatim: label) }
                    }
                }
            }
            Section {
                Button("Pivot.RemoveField", role: .destructive) {
                    onRemove()
                    dismiss()
                }
            }
        }
        .navigationTitle(title)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct PivotValueSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let formula: String?
    @Binding var aggregation: PivotAggregation
    @Binding var share: PivotShare?
    let aggregations: [PivotAggregation]
    let onRemove: () -> Void

    var body: some View {
        Form {
            Section {
                if let formula {
                    Text(verbatim: formula).font(.body.monospaced()).textSelection(.enabled)
                } else {
                    Picker("Pivot.Summarize", selection: $aggregation) {
                        ForEach(aggregations, id: \.self) { item in
                            Text(PivotTablePanel.label(for: item)).tag(item)
                        }
                    }
                    .accessibilityIdentifier("pivotSummarize")
                }
                Picker("Pivot.ShowAs", selection: $share) {
                    Text("Pivot.ShowAs.Value").tag(PivotShare?.none)
                    ForEach(PivotShare.allCases, id: \.self) { item in
                        Text(verbatim: item.label).tag(PivotShare?.some(item))
                    }
                }
                .accessibilityIdentifier("pivotShowAs")
            }
            Section {
                Button("Pivot.RemoveValue", role: .destructive) {
                    onRemove()
                    dismiss()
                }
            }
        }
        .navigationTitle(title)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct PivotSlicerItemsView: View {
    let title: String
    let items: [SlicerCache.Item]
    let labels: [Int: String]
    let isSelected: (Int) -> Binding<Bool>

    var body: some View {
        Form {
            Section("Pivot.Items") {
                ForEach(items, id: \.sharedIndex) { item in
                    Toggle(isOn: isSelected(item.sharedIndex)) {
                        Text(verbatim: labels[item.sharedIndex] ?? PivotTable.blankCaption)
                    }
                }
            }
        }
        .navigationTitle(title)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
