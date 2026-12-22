import Foundation
import TablesEngine

/// PivotTables: making one, and changing its fields, items and slicers.
extension Bridge {
    func performPivot(_ command: String, _ r: [String: Any]) throws -> Any? {
        switch command {
        case "pivotBegin":
            var made: PivotTable.ID?
            var failure: Error?
            session.change(layout: true) {
                do {
                    made = try session.workbook.pivotTableToEdit(at: session.selection, on: session.activeSheet.id)
                } catch {
                    failure = error
                }
            }
            if let failure { throw Failure(message: Self.message(for: failure)) }
            guard let made, let pivot = session.workbook.pivotTable(made) else { return nil }
            if pivot.sheetID != session.activeSheet.id {
                session.selectSheet(pivot.sheetID)
                session.selection = CellRange(pivot.location.start)
                session.anchor = pivot.location.start
            }
            return pivotInfo(pivot)
        case "pivotApply":
            guard let id = (r["id"] as? String).flatMap(UUID.init(uuidString:)),
                  var pivot = session.workbook.pivotTable(id) else { return nil }
            let cache = session.workbook.pivotCache(pivot.cacheID)
            let valid = { (field: Int) in pivot.fields.indices.contains(field) }
            let onRows = r["valuesOnRows"] as? Bool ?? pivot.valuesOnRows
            let axis = onRows ? pivot.rowFields : pivot.columnFields
            let position = Self.integer(r["valuesPosition"]) ?? axis.firstIndex(of: PivotTable.valuesField) ?? Int.max
            pivot.rowFields = Self.integers(r["rows"]).filter(valid)
            pivot.columnFields = Self.integers(r["columns"]).filter(valid)
            pivot.filters = Self.integers(r["filters"]).filter(valid).map { field in
                PivotFilter(field: field, selectedItem: pivot.filters.first { $0.field == field }?.selectedItem)
            }
            let before = pivot.dataFields
            pivot.dataFields = []
            for entry in r["values"] as? [[String: Any]] ?? [] {
                guard let field = Self.integer(entry["field"]), valid(field) else { continue }
                let aggregation = (entry["aggregation"] as? String).flatMap(PivotAggregation.init(rawValue:))
                if let from = Self.integer(entry["from"]), before.indices.contains(from), before[from].field == field {
                    pivot.dataFields.append(before[from])
                } else {
                    pivot.place(field: field, in: .values, cache: cache)
                }
                let index = pivot.dataFields.count - 1
                if let aggregation { pivot.setAggregation(aggregation, forValueAt: index) }
                let share = (entry["share"] as? String).flatMap(PivotShare.init(rawValue:))
                if share != pivot.dataFields[index].share { pivot.dataFields[index].share = share }
            }
            pivot.valuesOnRows = onRows
            pivot.valuesPosition = position
            pivot.showsRowGrandTotals = r["rowTotals"] as? Bool ?? pivot.showsRowGrandTotals
            pivot.showsColumnGrandTotals = r["columnTotals"] as? Bool ?? pivot.showsColumnGrandTotals
            for (key, value) in r["hidden"] as? [String: Any] ?? [:] {
                guard let field = Int(key), valid(field) else { continue }
                let hidden = Set(Self.integers(value))
                for item in pivot.fields[field].items.indices {
                    pivot.fields[field].items[item].isHidden = hidden.contains(item)
                }
                for index in pivot.filters.indices where pivot.filters[index].field == field {
                    pivot.filters[index].selectedItem = nil
                }
            }
            var slicers: [SlicerCache.ID: Set<Int>] = [:]
            for (key, value) in r["slicers"] as? [String: Any] ?? [:] { slicers[key] = Set(Self.integers(value)) }
            var failure: Error?
            session.change(layout: true) {
                do {
                    try session.workbook.applyPivotTable(
                        pivot, slicers: slicers, newSlicerFields: Self.integers(r["newSlicers"]).filter(valid))
                } catch {
                    failure = error
                }
            }
            if let failure { throw Failure(message: Self.message(for: failure)) }
            return nil
        case "pivotRefresh":
            guard let id = (r["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
            var failure: Error?
            session.change(layout: true) {
                do {
                    try session.workbook.refreshPivotTable(id)
                } catch {
                    failure = error
                }
            }
            if let failure { throw Failure(message: Self.message(for: failure)) }
            return nil
        default:
            return nil
        }
    }

    private static func message(for error: Error) -> String {
        (error as? PivotRefreshError)?.message ?? error.localizedDescription
    }

    private static func integer(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? Double).map(Int.init) ?? (value as? NSNumber)?.intValue
    }

    private static func integers(_ value: Any?) -> [Int] {
        (value as? [Any] ?? []).compactMap(integer)
    }

    private func pivotInfo(_ pivot: PivotTable) -> [String: Any] {
        let workbook = session.workbook
        let cache = workbook.pivotCache(pivot.cacheID)
        let fields = pivot.fields.indices.map { field -> [String: Any] in
            let area: String
            if pivot.rowFields.contains(field) {
                area = "rows"
            } else if pivot.columnFields.contains(field) {
                area = "columns"
            } else if pivot.filters.contains(where: { $0.field == field }) {
                area = "filters"
            } else {
                area = "none"
            }
            let only = pivot.filters.first { $0.field == field }?.selectedItem
            let items = workbook.pivotItemLabels(of: pivot, field: field).enumerated().compactMap { position, label in
                label.map { label -> [String: Any] in
                    let hidden = only.map { $0 != position } ?? pivot.fields[field].items[position].isHidden
                    return ["position": position, "label": label, "hidden": hidden]
                }
            }
            return ["name": pivot.fields[field].name, "area": area, "items": area == "none" ? [] : items,
                    "formula": cache?.formula(for: field) ?? ""]
        }
        let slicers = workbook.slicerCaches(for: pivot).map { slicer -> [String: Any] in
            let labels = workbook.slicerItemLabels(of: slicer)
            return [
                "id": slicer.id, "caption": slicer.captions.first ?? slicer.sourceName,
                "items": slicer.items.map { item in
                    ["index": item.sharedIndex, "label": labels[item.sharedIndex] ?? PivotTable.blankCaption,
                     "selected": item.isSelected] as [String: Any]
                },
            ]
        }
        return [
            "id": pivot.id.uuidString, "name": pivot.name, "fields": fields,
            "rows": pivot.rowFields, "columns": pivot.columnFields, "filters": pivot.filters.map(\.field),
            "values": pivot.dataFields.map { data in
                ["name": data.name, "field": data.field, "aggregation": data.aggregation.rawValue,
                 "share": data.share?.rawValue ?? ""] as [String: Any]
            },
            "valuesOnRows": pivot.valuesOnRows, "valuesPosition": pivot.valuesPosition,
            "rowTotals": pivot.showsRowGrandTotals, "columnTotals": pivot.showsColumnGrandTotals,
            "slicers": slicers, "sliceable": workbook.pivotFieldsWithoutSlicer(of: pivot),
            "shares": PivotShare.allCases.map { ["id": $0.rawValue, "label": $0.label] },
        ]
    }
}
