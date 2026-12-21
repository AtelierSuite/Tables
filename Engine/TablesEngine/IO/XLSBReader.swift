import Foundation

enum XLSBReader {
    private typealias Parts = XLSXReader.PackagePreservation
    private static let invalid = WorkbookImport.Failure.unreadable

    private struct Record {
        let bytes: ArraySlice<UInt8>

        func bits(_ offset: Int, _ width: Int) throws -> UInt64 {
            guard offset >= 0, offset + width <= bytes.count else { throw invalid }
            let start = bytes.startIndex + offset
            return bytes[start..<(start + width)].reversed().reduce(0) { ($0 << 8) | UInt64($1) }
        }

        func number(_ offset: Int, _ width: Int = 4) throws -> Int {
            guard let value = Int(exactly: try bits(offset, width)) else { throw invalid }
            return value
        }

        func formulaOffset(kind: Int) throws -> Int {
            let offset: Int
            switch kind {
            case 8: offset = 14 + 2 * (try number(8))
            case 9: offset = 18
            default: offset = 11
            }
            return offset
        }

        func formula(at offset: Int) throws -> (tokens: ArraySlice<UInt8>, extra: ArraySlice<UInt8>) {
            let count = try number(offset)
            guard count > 0, count <= 16384, count <= bytes.count - offset - 8 else { throw invalid }
            let start = bytes.startIndex + offset + 4
            let length = try number(offset + 4 + count)
            let extra = start + count + 4
            guard length <= bytes.endIndex - extra else { throw invalid }
            return (bytes[start..<(start + count)], bytes[extra..<(extra + length)])
        }

        func range() throws -> CellRange {
            let top = try number(0), bottom = try number(4)
            let left = try number(8), right = try number(12)
            guard top <= bottom, bottom < Worksheet.maximumRowCount,
                  left <= right, right < Worksheet.maximumColumnCount else { throw invalid }
            return CellRange(start: CellAddress(row: top, column: left), end: CellAddress(row: bottom, column: right))
        }

        func string(_ offset: Int) throws -> String {
            let count = try number(offset)
            guard count <= (bytes.count - offset - 4) / 2 else { throw invalid }
            let start = bytes.startIndex + offset + 4
            guard let text = String(bytes: bytes[start..<(start + 2 * count)], encoding: .utf16LittleEndian)
            else { throw invalid }
            return text
        }
    }

    private struct Name {
        var text: String
        var scope: Int?
        var hidden: Bool
        var tokens: ArraySlice<UInt8>
        var extra: ArraySlice<UInt8>

        init?(_ record: Record, indexes: [Int?]) {
            guard let flags = try? record.number(0, 2), flags & 0x2E == 0,
                  let sheet = try? record.bits(5, 4), let length = try? record.number(9), (1...255).contains(length),
                  let value = try? record.string(9), case .definedName(nil, _) = try? FormulaParser.parse(value),
                  let expression = try? record.formula(at: 13 + 2 * length) else { return nil }
            if sheet != 0xFFFF_FFFF {
                guard let i = Int(exactly: sheet), indexes.indices.contains(i), let index = indexes[i] else { return nil }
                scope = index
            }
            text = value
            hidden = flags & 1 != 0
            tokens = expression.tokens
            extra = expression.extra
        }
    }

    private static func records(_ data: Data, _ visit: (Int, Record) throws -> Void) throws {
        let bytes = Array(data)
        var position = 0
        func integer(_ limit: Int) throws -> Int {
            var value = 0
            for i in 0..<limit {
                guard position < bytes.count else { throw invalid }
                let byte = bytes[position]
                position += 1
                value |= Int(byte & 127) << (7 * i)
                if byte < 128 { return value }
            }
            throw invalid
        }
        while position < bytes.count {
            let kind = try integer(2), length = try integer(4)
            guard length <= bytes.count - position else { throw invalid }
            try visit(kind, Record(bytes: bytes[position..<(position + length)]))
            position += length
        }
    }

    static func workbook(from entries: [String: Data]) throws -> Workbook {
        guard let book = entries["xl/workbook.bin"] else { throw invalid }
        let links = Parts.relationships(in: entries["xl/_rels/workbook.bin.rels"])
        var strings: [String] = [], formats = XLSXReader.builtInNumberFormats
        var styles: [Int] = [], inStyles = false
        var sheets: [(name: String, state: Int, path: String)] = []
        var sheetIndexes: [Int?] = [], localBooks: [Bool] = []
        var references: [(first: Int, last: Int)?] = []
        var nameRecords: [Record] = []
        var macDates = false, skippedCharts = false
        try records(book) { kind, record in
            switch kind {
            case 39: nameRecords.append(record)
            case 355, 357, 358, 667:
                // External books, same-sheet names and add-ins occupy slots alongside BrtSupSelf.
                localBooks.append(kind == 357)
            case 362:
                let count = try record.number(0)
                guard count <= (record.bytes.count - 4) / 12 else { throw invalid }
                for index in 0..<min(count, 65_536 - references.count) {
                    let offset = 4 + index * 12
                    let book = try record.number(offset)
                    let first = try record.number(offset + 4), last = try record.number(offset + 8)
                    guard localBooks.indices.contains(book), localBooks[book],
                          sheetIndexes.indices.contains(first), sheetIndexes.indices.contains(last),
                          let start = sheetIndexes[first], let end = sheetIndexes[last],
                          end - start == last - first else {
                        references.append(nil)
                        continue
                    }
                    references.append((start, end))
                }
            default: break
            }
            if kind == 153 { macDates = try record.number(0) & 1 != 0 }
            guard kind == 156 else { return }
            var offset = 8
            var id = try? record.string(offset)
            if !links.contains(where: { $0.id == id }), try record.number(4) == 0 {
                // Early binary workbooks use an extra word before the sheet ID.
                offset = 12
                id = try record.string(offset)
                let nameOffset = offset + 4 + 2 * (try record.number(offset))
                let length = try record.number(nameOffset)
                guard length <= 31, nameOffset + 4 + 2 * length == record.bytes.count else { throw invalid }
            }
            guard let id, !id.isEmpty, let link = links.first(where: { $0.id == id }) else { throw invalid }
            if link.type.hasSuffix("/chartsheet") {
                sheetIndexes.append(nil)
                skippedCharts = true
                return
            }
            sheetIndexes.append(sheets.count)
            guard link.type.hasSuffix("/worksheet"), let path = Parts.packagePath(of: link, relativeTo: "xl") else { throw invalid }
            let name = try record.string(offset + 4 + 2 * record.number(offset))
            sheets.append((name, try record.number(0), path))
        }
        guard !sheets.isEmpty else { throw invalid }
        if let table = entries["xl/sharedStrings.bin"] {
            try records(table) { kind, record in
                if kind == 19 { strings.append(try record.string(1)) }
            }
        }
        if let table = entries["xl/styles.bin"] {
            try records(table) { kind, record in
                switch kind {
                case 617: inStyles = true
                case 618: inStyles = false
                case 44: formats[try record.number(0, 2)] = try record.string(2)
                case 47 where inStyles: styles.append(try record.number(2, 2))
                default: break
                }
            }
        }
        var keptAsValues = false, hasFormulas = false
        let sheetNames = sheets.map(\.name)
        let names = nameRecords.map { Name($0, indexes: sheetIndexes) }
        var localNames: [Int: Set<String>] = [:]
        for case let name? in names {
            if let scope = name.scope { localNames[scope, default: []].insert(name.text.lowercased()) }
        }
        var active: Set<Int> = [], failed: Set<Int> = []
        var definitions: [Int: String] = [:]
        func resolve(_ index: Int, from sheet: Int?) -> String? {
            guard names.indices.contains(index), let name = names[index], !failed.contains(index) else { return nil }
            if definitions[index] == nil {
                guard active.count < 64, active.insert(index).inserted else { return nil }
                defer { active.remove(index) }
                guard let formula = XLSReader.binaryFormula(
                    name.tokens, at: nil, extra: name.extra, sheets: sheetNames, references: references,
                    name: { resolve($0, from: name.scope) }) else {
                    failed.insert(index)
                    return nil
                }
                definitions[index] = formula
            }
            if let owner = name.scope, owner != sheet {
                return "'" + sheetNames[owner].replacingOccurrences(of: "'", with: "''") + "'!" + name.text
            }
            if name.scope == nil, let sheet, localNames[sheet]?.contains(name.text.lowercased()) == true { return nil }
            return name.text
        }
        for index in names.indices { _ = resolve(index, from: nil) }
        let worksheets = try sheets.enumerated().map { sheetIndex, info -> Worksheet in
            guard let data = entries[info.path] else { throw invalid }
            var sheet = Worksheet(name: info.name)
            sheet.isHidden = info.state != 0
            sheet.isVeryHidden = info.state == 2
            var row = -1, inData = false, completed = false
            var shared: [CellAddress: (range: CellRange, tokens: ArraySlice<UInt8>, extra: ArraySlice<UInt8>)] = [:]
            var pending: [CellAddress: CellAddress] = [:]
            try records(data) { kind, record in
                if kind == 176 {
                    let range = try record.range()
                    sheet.rowCount = max(sheet.rowCount, range.end.row + 1)
                    sheet.columnCount = max(sheet.columnCount, range.end.column + 1)
                    sheet.mergedRanges.append(range)
                    return
                }
                if kind == 427 {
                    let range = try record.range()
                    if let formula = try? record.formula(at: 16) {
                        shared[range.start] = (range, formula.tokens, formula.extra)
                    }
                    return
                }
                if kind == 145 { inData = true; return }
                if kind == 146 { completed = inData; inData = false; return }
                guard inData else { return }
                if kind == 0 { row = try record.number(0); return }
                guard (2...11).contains(kind) else { return }
                let column = try record.number(0), style = try record.number(4, 3)
                guard row >= 0, row < Worksheet.maximumRowCount, column < Worksheet.maximumColumnCount else { throw invalid }
                var cell = Cell()
                if styles.indices.contains(style), let format = formats[styles[style]] { cell.style.numberFormat = format }
                let address = CellAddress(row: row, column: column)
                switch kind {
                case 2:
                    let rk = try record.bits(8, 4)
                    let value = rk & 2 == 0 ? Double(bitPattern: UInt64(rk & 0xFFFF_FFFC) << 32)
                        : Double(Int32(truncatingIfNeeded: rk) >> 2)
                    cell.value = .number(rk & 1 == 0 ? value : value / 100)
                case 3, 11: cell.value = .error(XLSReader.error(try record.number(8, 1)))
                case 4, 10: cell.value = .boolean(try record.number(8, 1) != 0)
                case 5, 9: cell.value = .number(Double(bitPattern: try record.bits(8, 8)))
                case 6, 8: cell.value = .text(try record.string(8))
                case 7:
                    let index = try record.number(8)
                    guard strings.indices.contains(index) else { throw invalid }
                    cell.value = .text(strings[index])
                default: return
                }
                if case .number(let value) = cell.value {
                    guard value.isFinite else { throw invalid }
                    if macDates, CellFormatter.isDateFormat(cell.style.numberFormat) { cell.value = .number(value + 1462) }
                }
                sheet.rowCount = max(sheet.rowCount, row + 1)
                sheet.columnCount = max(sheet.columnCount, column + 1)
                if kind >= 8 {
                    let offset = try record.formulaOffset(kind: kind)
                    if let (tokens, extra) = try? record.formula(at: offset) {
                        if tokens.count == 5, tokens.first == 1, try record.number(offset + 9) == 4,
                           let anchorRow = try? record.number(offset + 5), let anchorColumn = try? record.number(offset + 13) {
                            pending[address] = CellAddress(row: anchorRow, column: anchorColumn)
                        } else {
                            cell.formula = XLSReader.binaryFormula(
                                tokens, at: address, extra: extra, sheets: sheetNames, references: references,
                                name: { resolve($0, from: sheetIndex) })
                        }
                    }
                    if cell.formula != nil { hasFormulas = true }
                    else if pending[address] == nil { keptAsValues = true }
                }
                sheet.cells[address] = cell
            }
            guard completed else { throw invalid }
            for (address, anchor) in pending {
                guard let group = shared[anchor], group.range.contains(address),
                      let formula = XLSReader.binaryFormula(
                        group.tokens, at: address, extra: group.extra, sheets: sheetNames, references: references,
                        name: { resolve($0, from: sheetIndex) }) else {
                    keptAsValues = true
                    continue
                }
                sheet.cells[address]?.formula = formula
                hasFormulas = true
            }
            return sheet
        }
        var workbook = Workbook(sheets: worksheets)
        for index in names.indices {
            guard let name = names[index], let formula = definitions[index] else { continue }
            workbook.definedNames.append(DefinedName(name: name.text, formula: formula,
                                                    scope: name.scope.map { worksheets[$0].id }, isHidden: name.hidden))
        }
        workbook.unsupportedFeatures.record(.formatting, isPreserved: false)
        if keptAsValues { workbook.unsupportedFeatures.record(.formulasAsValues, isPreserved: false) }
        if entries["xl/vbaProject.bin"] != nil { workbook.unsupportedFeatures.record(.macros, isPreserved: false) }
        if skippedCharts { workbook.unsupportedFeatures.record(.chartsAndImages, isPreserved: false) }
        if hasFormulas { workbook.recalculate() }
        return workbook
    }
}
