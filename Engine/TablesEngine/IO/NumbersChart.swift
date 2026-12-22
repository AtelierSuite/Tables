import Foundation

public struct NumbersChart: Identifiable, Hashable, Sendable {
    public struct Frame: Hashable, Sendable {
        public var x: Float
        public var y: Float
        public var width: Float
        public var height: Float
        public let canResize: Bool

        public var isValid: Bool {
            x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
        }

        init?(_ drawable: ProtobufMessage) {
            guard let geometry = drawable.message(1), let position = geometry.message(1), let size = geometry.message(2),
                  let x = position.float(1), let y = position.float(2),
                  let width = size.float(1), let height = size.float(2) else { return nil }
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            canResize = !drawable.bool(7)
            guard isValid else { return nil }
        }
    }

    public let id: UInt64
    let settingsID: UInt64
    public let isEditable: Bool
    public var title: String
    public var showsLegend: Bool
    public var altText: String
    public var frame: Frame?
    private let plot: Chart?
    private let links: GridLinks?

    private struct GridLinks: Hashable, Sendable {
        var data: [ChartReference?]
        var rows: [ChartReference?]
        var columns: [ChartReference?]
    }

    public var preview: Chart? {
        guard var chart = plot else { return nil }
        chart.title = title.isEmpty ? nil : ChartTitle(text: title)
        chart.legend = showsLegend ? .bottom : nil
        chart.altText = altText
        return chart
    }

    static func read(
        into book: inout Workbook, archive: IWAArchive, tables: [Worksheet.ID: NumbersSource.Table]
    ) {
        let ids = archive.identifiers(ofType: NumbersReader.ObjectType.chartDrawable)
        guard !ids.isEmpty else { return }
        let owners = Dictionary(grouping: ids) { archive[$0]?.message.message(10000)?.message(10)?.uint(1) }
        let names = NumbersSource.sheetNames(of: book, tables: tables)
        let context = NumbersFormula.Context(host: CellAddress(row: 0, column: 0), hostTable: nil, sheetNames: names)
        var visited = Set<UInt64>()
        for index in book.sheets.indices {
            guard let sheet = tables[book.sheets[index].id]?.sheetIdentifier, visited.insert(sheet).inserted,
                  let info = archive[sheet]?.message else { continue }
            for ref in info.messages(2) {
                guard let id = ref.uint(1), let record = archive[id], record.type == NumbersReader.ObjectType.chartDrawable,
                      let drawable = record.message.message(1), drawable.message(2)?.uint(1) == sheet,
                      let chart = record.message.message(10000), let settingsID = chart.message(10)?.uint(1),
                      let settings = archive[settingsID], settings.type == 5023,
                      let options = settings.message.message(10000) else { continue }
                let editable = !drawable.bool(5) && owners[settingsID]?.count == 1
                    && archive.patchedObjects.isDisjoint(with: [id, settingsID, sheet])
                let links = gridLinks(chart, archive: archive, context: context, book: book)
                let plot = links.flatMap { preview(chart, links: $0) }
                let item = NumbersChart(
                    id: id, settingsID: settingsID, isEditable: editable,
                    title: options.bool(21) ? options.string(23) ?? "" : "",
                    showsLegend: options.bool(20), altText: drawable.string(8) ?? "", frame: Frame(drawable), plot: plot, links: links)
                book.sheets[index].numbersCharts.append(item)
            }
        }
    }

    static func accepts(_ charts: [NumbersChart], from originals: [NumbersChart]) -> Bool {
        guard charts.count == originals.count else { return false }
        for (item, old) in zip(charts, originals) where item != old {
            guard old.isEditable else { return false }
            var allowed = old
            allowed.title = item.title
            allowed.showsLegend = item.showsLegend
            allowed.altText = item.altText
            if item.frame != old.frame {
                guard let frame = item.frame, let original = old.frame, frame.isValid,
                      frame.canResize == original.canResize,
                      original.canResize || (frame.width == original.width && frame.height == original.height) else { return false }
                allowed.frame = frame
            }
            if allowed != item { return false }
        }
        return true
    }

    private static func gridLinks(
        _ chart: ProtobufMessage, archive: IWAArchive, context: NumbersFormula.Context, book: Workbook
    ) -> GridLinks? {
        guard chart.int(5) == 1, let grid = chart.message(7) else { return nil }
        let rows = grid.messages(3)
        let labels = grid.strings(1), columns = grid.strings(2)
        guard !rows.isEmpty, rows.count == labels.count, !columns.isEmpty else { return nil }
        guard let id = chart.message(8)?.uint(1), !archive.patchedObjects.contains(id),
              let formulas = archive[id]?.message.message(3) else { return nil }
        func references(_ field: Int) -> [ChartReference?] {
            formulas.messages(field).map { expression in
                guard let nodes = expression.message(1)?.messages(1), nodes.count >= 2,
                      let wrapper = nodes.last, wrapper.int(1) == 16, wrapper.int(2) == 175, wrapper.int(3) == 1,
                      let text = NumbersFormula.formula(from: Array(nodes.dropLast()), context: context) else { return nil }
                if let reference = ChartReference(formula: text, in: book) {
                    let range = reference.range
                    guard range.rowRange.count <= rows.count + columns.count,
                          range.columnRange.count <= rows.count + columns.count,
                          range.rowRange.count == 1 || range.columnRange.count == 1 else { return nil }
                    return reference
                }
                guard let bang = text.lastIndex(of: "!") else { return nil }
                let prefix = text[...bang], parts = text[text.index(after: bang)...].split(separator: ":")
                guard parts.count == 2, parts[0] == parts[1],
                      let first = ChartReference(formula: "\(prefix)\(parts[0])1", in: book),
                      let sheet = book[first.sheetID] else { return nil }
                let start = sheet.tableEdges?.headerRows ?? 0
                guard sheet.rowCount - start - (sheet.tableEdges?.footerRows ?? 0) == columns.count else { return nil }
                let column = first.range.start.column
                return ChartReference(sheetID: sheet.id, range: CellRange(
                    start: CellAddress(row: start, column: column),
                    end: CellAddress(row: start + columns.count - 1, column: column)))
            }
        }
        let data = references(1), rowsBySource = references(3), columnsBySource = references(4)
        let transposed = formulas.int(5) == 2 ||
            (formulas.int(5) == nil && rowsBySource.count == columns.count && labels.count != columns.count)
        return GridLinks(data: data, rows: transposed ? columnsBySource : rowsBySource,
                         columns: transposed ? rowsBySource : columnsBySource)
    }

    func refreshedGrid(_ grid: ProtobufMessage, from original: Workbook, to book: Workbook) -> ProtobufMessage? {
        guard let links else { return nil }
        var updated = grid
        var changed = false
        for (field, refs) in [(1, links.rows), (2, links.columns)] {
            var labels = grid.strings(field)
            var edited = false
            for index in labels.indices where refs.indices.contains(index) {
                guard let ref = refs[index], ref.range.isSingleCell,
                      let before = original[ref.sheetID]?[ref.range.start], let after = book[ref.sheetID]?[ref.range.start],
                      before.value != after.value || before.style.numberFormat != after.style.numberFormat else { continue }
                let text = CellFormatter.displayText(for: after)
                if labels[index] != text {
                    labels[index] = text
                    edited = true
                }
            }
            if edited {
                updated.set(field, labels.map { .bytes(Array($0.utf8)[...]) })
                changed = true
            }
        }
        var rows = grid.messages(3)
        var changedRows = false
        for index in rows.indices where links.data.indices.contains(index) {
            guard let ref = links.data[index], let before = original[ref.sheetID], let after = book[ref.sheetID] else { continue }
            var cells = rows[index].messages(1)
            guard cells.count == ref.range.rowRange.count * ref.range.columnRange.count else { continue }
            var edited = false
            for (column, address) in ref.range.addresses.enumerated() {
                let cell = after[address]
                guard before[address].value != cell.value, !CellFormatter.isDateFormat(cell.style.numberFormat),
                      cells[column].fields.allSatisfy({ $0.number == 1 }) else { continue }
                switch cell.value {
                case .number(let value) where value.isFinite:
                    cells[column].set(1, [.fixed64(value.bitPattern)])
                case .empty, .text, .error:
                    guard cells[column].double(1) != nil else { continue }
                    cells[column].set(1, [])
                default: continue
                }
                edited = true
            }
            if edited {
                rows[index].set(1, messages: cells)
                changedRows = true
            }
        }
        if changedRows { updated.set(3, messages: rows) }
        return changed || changedRows ? updated : nil
    }

    private static func preview(_ chart: ProtobufMessage, links: GridLinks) -> Chart? {
        guard let type = chart.int(1), let grid = chart.message(7) else { return nil }
        let kind: ChartKind
        switch type {
        case 1, 6: kind = .column
        case 2, 7: kind = .bar
        case 3: kind = .line
        case 4, 8: kind = .area
        case 5: kind = .pie
        case 9: kind = .scatter
        case 22: kind = .bubble
        case 25: kind = .doughnut
        default: return nil
        }
        let rows = grid.messages(3)
        let labels = grid.strings(1), columns = grid.strings(2)
        guard !rows.isEmpty, rows.count == labels.count, !columns.isEmpty else { return nil }
        let data = links.data, rowLabels = links.rows, columnLabels = links.columns
        func combined(_ refs: [ChartReference?], count: Int) -> ChartReference? {
            let valid = refs.prefix(count).compactMap { $0 }
            guard valid.count == count, let first = valid.first, let last = valid.last else { return nil }
            let range = CellRange(start: first.range.start, end: last.range.end)
            guard range.rowRange.count <= count, range.columnRange.count <= count,
                  range.rowRange.count * range.columnRange.count == count else { return nil }
            for (ref, address) in zip(valid, range.addresses) where ref.sheetID != first.sheetID || ref.range != CellRange(address) {
                return nil
            }
            return ChartReference(sheetID: first.sheetID, range: range)
        }
        var plot = Chart(name: kind.label, kind: kind)
        if (6...8).contains(type) { plot.grouping = .stacked }
        var sources: [ChartSource] = []
        for (index, row) in rows.enumerated() {
            let cells = row.messages(1)
            guard cells.count == columns.count else { return nil }
            let values: [CellValue] = cells.map {
                guard let n = $0.double(1), n.isFinite else { return .empty }
                return .number(n)
            }
            guard data.indices.contains(index), let reference = data[index],
                  reference.range.rowRange.count * reference.range.columnRange.count == columns.count else { return nil }
            sources.append(ChartSource(reference: reference, cache: values))
        }
        if kind == .scatter || kind == .bubble {
            guard sources.count == (kind == .bubble ? 3 : 2) else { return nil }
            var series = ChartSeries()
            series.categories = sources[0]
            series.values = sources[1]
            if kind == .bubble { series.bubbleSizes = sources[2] }
            series.showsLine = false
            series.name = ChartSource(cache: [.text(labels[1])])
            plot.series = [series]
        } else if kind.isRadial && columns.count == 1 {
            var series = ChartSeries()
            series.categories = ChartSource(reference: combined(rowLabels, count: rows.count), cache: labels.map(CellValue.text))
            guard let reference = combined(data, count: rows.count) else { return nil }
            series.values = ChartSource(reference: reference, cache: sources.flatMap(\.cache))
            plot.series = [series]
            plot.variesColors = true
        } else {
            let categories = ChartSource(reference: combined(columnLabels, count: columns.count), cache: columns.map(CellValue.text))
            for index in sources.indices {
                var series = ChartSeries()
                series.name = ChartSource(reference: rowLabels.count == labels.count ? rowLabels[index] : nil, cache: [.text(labels[index])])
                series.categories = categories
                series.values = sources[index]
                plot.series.append(series)
            }
        }
        return plot
    }
}
