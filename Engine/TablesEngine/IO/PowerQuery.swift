import Foundation

extension Workbook {
    public enum QueryError: LocalizedError {
        case unsupported, conflict

        public var errorDescription: String? {
            switch self {
            case .unsupported: return String(localized: "Query.Unsupported", bundle: .engine)
            case .conflict: return String(localized: "Query.Conflict", bundle: .engine)
            }
        }
    }

    public var hasQueryTables: Bool {
        preservedPackage.parts["xl/connections.xml"] != nil &&
            preservedPackage.parts.keys.contains { $0.hasPrefix("xl/queryTables/") && $0.hasSuffix(".xml") }
    }

    public mutating func refreshQueries() throws {
        var copy = self
        do {
            let targets = try queryTargets()
            let outputs = Set(targets.keys)
            let snapshot = self
            var program = try PowerQueryM(querySection()) { name in
                try snapshot.querySource(name, excluding: outputs)
            }
            for (index, name) in targets {
                let result = try program.evaluate(name)
                try copy.replaceQueryRows(result, at: index)
            }
        } catch let error as QueryError { throw error }
        catch { throw QueryError.unsupported }
        copy.calculationMemo = CalculationMemoBox()
        copy.recalculate()
        try copy.refreshChangedPivotSources(from: self)
        self = copy
    }

    private func querySection() throws -> String {
        var section: String?
        for (path, data) in preservedPackage.parts where path.hasPrefix("customXml/item") && path.hasSuffix(".xml") {
            guard data.count <= 32_000_000 else { throw QueryError.unsupported }
            var xml = data
            if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
                guard let text = String(data: data, encoding: .utf16), let start = text.firstIndex(of: "<") else { continue }
                let content = text[start...]
                if content.hasPrefix("<?xml"), let end = content.firstIndex(of: ">") {
                    xml = Data(content[content.index(after: end)...].utf8)
                } else { xml = Data(content.utf8) }
            }
            guard let root = try? XMLLite.parse(xml), root.name == "DataMashup",
                  root.qualifiedAttributes.values.contains("http://schemas.microsoft.com/DataMashup") else { continue }
            guard section == nil, let bytes = Data(base64Encoded: root.text.filter { !$0.isWhitespace }),
                  bytes.count >= 8, bytes.prefix(4).allSatisfy({ $0 == 0 }) else { throw QueryError.unsupported }
            let length = bytes[4..<8].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            guard let size = Int(exactly: length), size <= bytes.count - 8 else { throw QueryError.unsupported }
            let formula = try ZipArchive.entry("Formulas/Section1.m", in: Data(bytes[8..<(8 + size)]), limit: 1_000_000)
            section = String(data: formula, encoding: .utf8)
        }
        guard let section else { throw QueryError.unsupported }
        return section
    }

    private func queryTargets() throws -> [Int: String] {
        typealias Package = XLSXReader.PackagePreservation
        let parts = preservedPackage.parts
        guard let connections = parts["xl/connections.xml"] else { throw QueryError.unsupported }
        let entries = try XMLLite.parse(connections).children(named: "connection")
        var targets: [Int: String] = [:]
        var paths = Set<String>()
        for (index, table) in tables.enumerated() {
            guard let path = self[table.sheetID]?.tableFilterParts[table.range] else { continue }
            let links = Package.relationships(in: parts[Package.relationshipsPath(for: path)])
            for link in links where link.type.hasSuffix("/queryTable") {
                guard let queryPath = Package.packagePath(of: link, relativeTo: Package.directory(of: path)),
                      let data = parts[queryPath], paths.insert(queryPath).inserted,
                      let id = try XMLLite.parse(data).attribute("connectionId"),
                      entries.filter({ $0.attribute("id") == id }).count == 1,
                      let db = entries.first(where: { $0.attribute("id") == id })?.firstChild(named: "dbPr"),
                      let connection = db.attribute("connection") else { throw QueryError.unsupported }
                var properties: [String: String] = [:]
                for field in connection.split(separator: ";") {
                    let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    guard pair.count == 2 else { throw QueryError.unsupported }
                    properties[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = String(pair[1])
                }
                if let location = properties["location"], location.count >= 2, location.hasPrefix("\""), location.hasSuffix("\"") {
                    properties["location"] = location.dropFirst().dropLast().replacingOccurrences(of: "\"\"", with: "\"")
                }
                guard properties["provider"]?.lowercased() == "microsoft.mashup.oledb.1",
                      properties["data source"] == "$Workbook$", let name = properties["location"],
                      db.attribute("command") == "SELECT * FROM [\(name)]", targets[index] == nil
                else { throw QueryError.unsupported }
                targets[index] = name
            }
        }
        guard !targets.isEmpty, paths == Set(parts.keys.filter { $0.hasPrefix("xl/queryTables/") && $0.hasSuffix(".xml") })
        else { throw QueryError.unsupported }
        return targets
    }

    private func querySource(_ name: String, excluding outputs: Set<Int>) throws -> QueryRows {
        let indexes = tables.indices.filter { tables[$0].name == name }
        guard indexes.count == 1, let index = indexes.first, !outputs.contains(index) else { throw QueryError.unsupported }
        let table = tables[index]
        guard let sheet = self[table.sheetID], !table.columns.isEmpty,
              table.range.columnRange.count == table.columns.count, Set(table.columns).count == table.columns.count,
              table.range.rowRange.count <= 1_000_000 / table.columns.count,
              table.headerRowCount == 1, (0...1).contains(table.totalsRowCount)
        else { throw QueryError.unsupported }
        var result = QueryRows(columns: table.columns, rows: [])
        if let rows = table.dataRows {
            for row in rows {
                let values = try table.range.columnRange.map { column in
                    let cell = sheet[CellAddress(row: row, column: column)]
                    guard cell.value.errorValue == nil, cell.valueMetadata == nil,
                          !CellFormatter.isDateFormat(cell.style.numberFormat) else { throw QueryError.unsupported }
                    return cell.value
                }
                result.rows.append(values)
            }
        }
        return result
    }

    private mutating func replaceQueryRows(_ result: QueryRows, at index: Int) throws {
        let table = tables[index]
        guard let sheetIndex = self.index(of: table.sheetID), table.headerRowCount == 1, table.totalsRowCount == 0,
              table.columnDetails.allSatisfy({ $0.calculatedFormula == nil }),
              result.join == nil, !result.columns.isEmpty, result.rows.count <= 1_000_000 / result.columns.count,
              table.range.columnRange.count == result.columns.count, Set(result.columns) == Set(table.columns),
              Set(result.columns).count == result.columns.count, table.columns.count == result.columns.count
        else { throw QueryError.unsupported }
        var sheet = sheets[sheetIndex]
        let old = table.range
        var area = old
        area.end.row = area.start.row + max(1, result.rows.count)
        var touched = old
        touched.end.row = max(old.end.row, area.end.row)
        guard touched.end.row < Worksheet.maximumRowCount, !sheet.isProtected,
              !sheet.mergedRanges.contains(where: touched.intersects), !sheet.spills.values.contains(where: touched.intersects),
              !sheet.comments.keys.contains(where: touched.contains), !sheet.hyperlinks.keys.contains(where: touched.contains),
              !sheet.dataTables.keys.contains(where: touched.contains),
              !sheet.dataValidations.contains(where: { $0.ranges.contains(where: touched.intersects) }),
              !sheet.tableFormats.contains(where: { $0.range != old && $0.range.intersects(touched) }),
              !tables.indices.contains(where: { $0 != index && tables[$0].sheetID == sheet.id && tables[$0].range.intersects(touched) }),
              !pivotTables.contains(where: { $0.sheetID == sheet.id && ($0.location.intersects(touched) || $0.filterRange?.intersects(touched) == true) }),
              sheet.worksheetFilter?.range.intersects(touched) != true
        else { throw QueryError.conflict }
        guard let path = sheet.tableFilterParts[old], let data = preservedPackage.parts[path],
              let root = try? XMLLite.parse(data), root.attribute("tableType") == "queryTable",
              root.firstChild(named: "sortState") == nil, sheet.tableFilters[old]?.sortStateXML == nil,
              sheet.tableFilters[old]?.isEvaluable != false else { throw QueryError.unsupported }
        let order = try table.columns.map(result.index)
        for (offset, name) in table.columns.enumerated() {
            let header = CellAddress(row: old.start.row, column: old.start.column + offset)
            guard sheet[header].value == .text(name) else { throw QueryError.conflict }
        }
        for address in sheet.storedAddresses(in: touched) {
            let cell = sheet[address]
            guard cell.formula == nil, !cell.isSpilled, cell.arrayExtent == nil, cell.valueMetadata == nil,
                  cell.richText == nil, old.contains(address) || cell.isBlank else { throw QueryError.conflict }
            if address.row > area.end.row { sheet[address].value = .empty }
        }
        sheet.rowCount = max(sheet.rowCount, area.end.row + 1)
        for (offset, field) in order.enumerated() {
            let column = old.start.column + offset
            let style = sheet[CellAddress(row: old.start.row + 1, column: column)].style
            for row in (old.start.row + 1)...area.end.row {
                let address = CellAddress(row: row, column: column)
                let position = row - old.start.row - 1
                if row > old.end.row, sheet[address].style.isDefault { sheet[address].style = style }
                sheet[address].value = result.rows.isEmpty ? .empty : result.rows[position][field]
            }
        }
        var filter = sheet.tableFilters[old]
        sheet.setTableFilter(nil, in: old)
        sheet.tableFilterParts[old] = nil
        sheet.tableFilterParts[area] = path
        filter?.range = area
        sheet.setTableFilter(filter, in: area)
        if old != area {
            root.setAttribute("ref", area.a1)
            root.firstChild(named: "autoFilter")?.setAttribute("ref", area.a1)
            guard let xml = XMLLite.serialize(root) else { throw QueryError.unsupported }
            preservedPackage.parts[path] = Data(xml.utf8)
            tables[index].range = area
            for i in sheet.tableFormats.indices where sheet.tableFormats[i].range == old {
                sheet.tableFormats[i].range = area
            }
        }
        sheets[sheetIndex] = sheet
    }
}
