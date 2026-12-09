import SwiftUI
import TablesEngine

/// A PivotTable's fields: which are on its rows, columns and filters, what
/// it summarizes and how, which items it shows, and its slicers' buttons.
/// Changes are made to a copy and handed back on Done, so the whole edit is
/// one undo step.
struct PivotTablePanel: View {
    enum Outcome {
        case apply(PivotTable, slicers: [SlicerCache.ID: Set<Int>], newSlicers: [Int])
        case refresh
    }

    /// Called with what to do on Done or Refresh, and with `nil` on Cancel.
    let finish: (Outcome?) -> Void
    private let cache: PivotCache?
    private let itemLabels: [[String?]]
    private let slicers: [SlicerCache]
    private let slicerLabels: [SlicerCache.ID: [Int: String]]
    private let sliceable: [Int]
    @State private var pivot: PivotTable
    @State private var selections: [SlicerCache.ID: Set<Int>]
    @State private var newSlicers: [Int] = []

    private enum Placement: Hashable {
        case none, rows, columns, filters
    }

    init(workbook: Workbook, pivot: PivotTable, finish: @escaping (Outcome?) -> Void) {
        self.finish = finish
        cache = workbook.pivotCache(pivot.cacheID)
        itemLabels = pivot.fields.indices.map { workbook.pivotItemLabels(of: pivot, field: $0) }
        slicers = workbook.slicerCaches(for: pivot)
        slicerLabels = Dictionary(uniqueKeysWithValues: slicers.map { ($0.id, workbook.slicerItemLabels(of: $0)) })
        sliceable = workbook.pivotFieldsWithoutSlicer(of: pivot)
        _pivot = State(initialValue: pivot)
        _selections = State(initialValue: Dictionary(uniqueKeysWithValues: slicers.map { slicer in
            (slicer.id, Set(slicer.items.filter(\.isSelected).map(\.sharedIndex)))
        }))
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            form.formStyle(.grouped)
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
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { finish(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { finish(.apply(pivot, slicers: selections, newSlicers: newSlicers)) }
                        .accessibilityIdentifier("pivotDone")
                }
            }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                ForEach(pivot.fields.indices, id: \.self) { field in
                    HStack {
                        Picker(selection: placement(of: field)) {
                            Text("Pivot.Area.None").tag(Placement.none)
                            Text("Pivot.Area.Rows").tag(Placement.rows)
                            Text("Pivot.Area.Columns").tag(Placement.columns)
                            Text("Pivot.Area.Filters").tag(Placement.filters)
                        } label: {
                            Text(verbatim: pivot.fields[field].name)
                        }
                        .accessibilityIdentifier("pivotField.\(field)")
                        Button {
                            pivot.place(field: field, in: .values, cache: cache)
                        } label: {
                            Image(systemName: "sum")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Pivot.AddValue"))
                        .accessibilityIdentifier("pivotAddValue.\(field)")
                        .help(Text("Pivot.AddValue"))
                    }
                }
            } header: {
                Text("Pivot.Fields")
            } footer: {
                Text("Pivot.Fields.Footer")
            }

            Section("Pivot.Area.Values") {
                if pivot.dataFields.isEmpty {
                    Text("Pivot.Values.Empty").foregroundStyle(.secondary)
                }
                ForEach(pivot.dataFields.indices, id: \.self) { index in
                    valueRows(at: index)
                }
            }

            ForEach(placedFields, id: \.self) { field in
                Section {
                    DisclosureGroup("Pivot.Items") {
                        ForEach(itemLabels[field].indices, id: \.self) { item in
                            if let label = itemLabels[field][item] {
                                Toggle(isOn: isShown(item: item, of: field)) { Text(verbatim: label) }
                            }
                        }
                    }
                } header: {
                    Text(verbatim: pivot.fields[field].name)
                }
            }

            ForEach(slicers) { slicer in
                Section {
                    ForEach(slicer.items, id: \.sharedIndex) { item in
                        Toggle(isOn: isSelected(item.sharedIndex, in: slicer.id)) {
                            Text(verbatim: slicerLabels[slicer.id]?[item.sharedIndex] ?? PivotTable.blankCaption)
                        }
                    }
                } header: {
                    Text(String(
                        format: String(localized: "Pivot.Slicer"), slicer.captions.first ?? slicer.sourceName))
                }
            }

            if !sliceable.isEmpty {
                Section {
                    ForEach(newSlicers, id: \.self) { field in
                        Text(String(format: String(localized: "Pivot.Slicer"), pivot.fields[field].name))
                    }
                    Menu("Pivot.AddSlicer") {
                        ForEach(sliceable, id: \.self) { field in
                            Toggle(isOn: isNewSlicer(field)) { Text(verbatim: pivot.fields[field].name) }
                        }
                    }
                    .accessibilityIdentifier("pivotAddSlicer")
                } footer: {
                    Text("Pivot.AddSlicer.Footer")
                }
            }

            Section("Pivot.Totals") {
                Toggle("Pivot.Totals.Rows", isOn: $pivot.showsRowGrandTotals)
                Toggle("Pivot.Totals.Columns", isOn: $pivot.showsColumnGrandTotals)
            }
            #if !os(macOS)
            Section {
                Button("Pivot.Refresh") { finish(.refresh) }
                    .accessibilityIdentifier("pivotRefresh")
            } footer: {
                Text("Pivot.Refresh.Footer")
            }
            #endif
        }
    }

    /// The fields whose items can be shown and hidden: the ones laid out
    /// the last time the PivotTable was worked out.
    private var placedFields: [Int] {
        pivot.fields.indices.filter { field in
            itemLabels.indices.contains(field) && itemLabels[field].contains { $0 != nil }
                && (pivot.rowFields.contains(field) || pivot.columnFields.contains(field)
                    || pivot.filters.contains { $0.field == field })
        }
    }

    @ViewBuilder
    private func valueRows(at index: Int) -> some View {
        if pivot.dataFields.indices.contains(index) {
            let data = pivot.dataFields[index]
            HStack {
                Text(verbatim: data.name).fontWeight(.medium)
                Spacer()
                Button(role: .destructive) {
                    pivot.remove(field: data.field, valueIndex: index)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Pivot.RemoveValue"))
            }
            Picker("Pivot.Summarize", selection: Binding(
                get: { pivot.dataFields.indices.contains(index) ? pivot.dataFields[index].aggregation : data.aggregation },
                set: { pivot.setAggregation($0, forValueAt: index) }
            )) {
                ForEach(aggregations(including: data.aggregation), id: \.self) { aggregation in
                    Text(Self.label(for: aggregation)).tag(aggregation)
                }
            }
            .accessibilityIdentifier("pivotSummarize.\(index)")
            Picker("Pivot.ShowAs", selection: Binding(
                get: { pivot.dataFields.indices.contains(index) ? pivot.dataFields[index].share : nil },
                set: { if pivot.dataFields.indices.contains(index) { pivot.dataFields[index].share = $0 } }
            )) {
                Text("Pivot.ShowAs.Value").tag(PivotShare?.none)
                ForEach(PivotShare.allCases, id: \.self) { share in
                    Text(verbatim: share.label).tag(PivotShare?.some(share))
                }
            }
            .accessibilityIdentifier("pivotShowAs.\(index)")
        }
    }

    private func aggregations(including current: PivotAggregation) -> [PivotAggregation] {
        PivotAggregation.common.contains(current) ? PivotAggregation.common : PivotAggregation.common + [current]
    }

    private static func label(for aggregation: PivotAggregation) -> String {
        switch aggregation {
        case .sum: return String(localized: "Pivot.Aggregation.Sum")
        case .count: return String(localized: "Pivot.Aggregation.Count")
        case .average: return String(localized: "Pivot.Aggregation.Average")
        case .max: return String(localized: "Pivot.Aggregation.Max")
        case .min: return String(localized: "Pivot.Aggregation.Min")
        default: return aggregation.label
        }
    }

    private func placement(of field: Int) -> Binding<Placement> {
        Binding(
            get: {
                if pivot.rowFields.contains(field) { return .rows }
                if pivot.columnFields.contains(field) { return .columns }
                if pivot.filters.contains(where: { $0.field == field }) { return .filters }
                return .none
            },
            set: { placement in
                switch placement {
                case .none: pivot.remove(field: field)
                case .rows: pivot.place(field: field, in: .rows)
                case .columns: pivot.place(field: field, in: .columns)
                case .filters: pivot.place(field: field, in: .filters)
                }
            })
    }

    private func isShown(item: Int, of field: Int) -> Binding<Bool> {
        Binding(
            get: {
                guard pivot.fields[field].items.indices.contains(item) else { return false }
                if let only = pivot.filters.first(where: { $0.field == field })?.selectedItem { return only == item }
                return !pivot.fields[field].items[item].isHidden
            },
            set: { shown in
                guard pivot.fields[field].items.indices.contains(item) else { return }
                // A filter showing one item now shows what its items say.
                for index in pivot.filters.indices where pivot.filters[index].field == field {
                    guard let only = pivot.filters[index].selectedItem else { continue }
                    for other in pivot.fields[field].items.indices {
                        pivot.fields[field].items[other].isHidden = other != only
                    }
                    pivot.filters[index].selectedItem = nil
                }
                pivot.fields[field].items[item].isHidden = !shown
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
            })
    }
}
