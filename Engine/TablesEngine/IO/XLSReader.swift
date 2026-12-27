import Foundation

/// Reads a legacy `.xls` workbook (BIFF8, Excel 97 to 2003): its sheets,
/// values, formulas, defined names, merged cells, frozen panes, sized and
/// hidden rows and columns, and the font, fill, alignment and number format
/// of its cells. Saving it afterwards makes an `.xlsx`.
public enum XLSReader {
    public enum Failure: Error, Equatable, Sendable {
        case notAWorkbook
        /// Locked with a password, which only the newer format's lock is opened for.
        case encrypted
        /// Older than Excel 97.
        case tooOld
    }

    public static func isWorkbook(_ file: CompoundFile) -> Bool {
        file.root.stream(named: "Workbook") != nil || file.root.stream(named: "Book") != nil
    }

    public static func workbook(from data: Data) throws -> Workbook {
        guard let file = try? CompoundFile(data: data) else { throw Failure.notAWorkbook }
        return try workbook(from: file)
    }

    public static func workbook(from file: CompoundFile) throws -> Workbook {
        guard let stream = file.root.stream(named: "Workbook") else {
            throw file.root.stream(named: "Book") != nil ? Failure.tooOld : Failure.notAWorkbook
        }
        var reader = Reader(bytes: [UInt8](stream))
        return try reader.workbook()
    }

    static func binaryFormula(
        _ tokens: ArraySlice<UInt8>, at address: CellAddress?, extra: ArraySlice<UInt8> = [],
        sheets: [String] = [], references: [(first: Int, last: Int)?] = [], name: ((Int) -> String?)? = nil
    ) -> String? {
        guard extra.count <= 1_048_576 else { return nil }
        let record = Record(type: 0, data: Array(tokens) + extra)
        let reader = Reader(bytes: [], sheets: sheets, references: references)
        return reader.formula(in: record, at: 0, size: tokens.count, base: address, wide: true, name: name)
    }

    // MARK: - Records

    private struct Record {
        var type: Int
        var data: [UInt8]
        /// Where in `data` each continuation began.
        var breaks: [Int] = []

        func byte(_ offset: Int) -> Int {
            offset >= 0 && offset < data.count ? Int(data[offset]) : 0
        }
        func word(_ offset: Int) -> Int { byte(offset) | byte(offset + 1) << 8 }
        func long(_ offset: Int) -> Int { word(offset) | word(offset + 2) << 16 }
        func double(_ offset: Int) -> Double {
            var bits: UInt64 = 0
            for index in (0..<8).reversed() { bits = bits << 8 | UInt64(byte(offset + index)) }
            return Double(bitPattern: bits)
        }
        var count: Int { data.count }

        /// Text whose length came before it: a flags byte, then one or two bytes a character.
        func text(at offset: Int, length: Int) -> (text: String, end: Int) {
            let wide = byte(offset) & 1 != 0
            var units: [UInt16] = []
            units.reserveCapacity(length)
            var at = offset + 1
            for _ in 0..<length {
                guard at < count else { break }
                units.append(UInt16(wide ? word(at) : byte(at)))
                at += wide ? 2 : 1
            }
            return (String(decoding: units, as: UTF16.self), at)
        }
    }

    private struct Reader {
        let bytes: [UInt8]

        func records(from start: Int) -> [Record] {
            var records: [Record] = []
            var offset = start
            var depth = 0
            // Inside a substream of the one being read, such as a chart drawn on a sheet.
            var isNested = false
            while offset >= 0, offset + 4 <= bytes.count {
                let type = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
                let length = Int(bytes[offset + 2]) | Int(bytes[offset + 3]) << 8
                let end = min(bytes.count, offset + 4 + length)
                if type == 0x0809 { depth += 1 }
                if type != 0x3C { isNested = depth > 1 }
                if isNested {
                    // Its records are its own, not the sheet's.
                } else if type == 0x3C, !records.isEmpty {
                    // A continuation joins the record before it.
                    records[records.count - 1].breaks.append(records[records.count - 1].data.count)
                    records[records.count - 1].data += bytes[(offset + 4)..<end]
                } else {
                    records.append(Record(type: type, data: Array(bytes[(offset + 4)..<end])))
                }
                offset = end
                if type == 0x0A {
                    depth -= 1
                    if depth <= 0 { break }
                }
            }
            return records
        }

        // MARK: Workbook

        private var strings: [String] = []
        private var fonts: [CellStyle] = []
        private var formats = XLSXReader.builtInNumberFormats
        private var styles: [CellStyle] = []
        private var palette = XLSReader.defaultPalette
        private var usesMacDates = false
        private var sheetNames: [String] = []
        /// For each reference a formula makes to sheets: the first and last, or nil when they are in another file.
        private var sheetReferences: [(first: Int, last: Int)?] = []
        /// The book each of those references points into, for the names add-ins lend.
        private var sheetReferencesBooks: [Int] = []
        private var books: [(isOwn: Bool, names: [String])] = []
        private var names: [String] = []
        private var keptAsValues = false

        init(bytes: [UInt8], sheets: [String] = [], references: [(first: Int, last: Int)?] = []) {
            self.bytes = bytes
            sheetNames = sheets
            sheetReferences = references
        }

        mutating func workbook() throws -> Workbook {
            let globals = records(from: 0)
            guard let first = globals.first, first.type == 0x0809 else { throw Failure.notAWorkbook }
            guard first.word(0) == 0x0600 else { throw Failure.tooOld }
            guard !globals.contains(where: { $0.type == 0x2F }) else { throw Failure.encrypted }

            var bounds: [(offset: Int, name: String, visibility: Int, kind: Int)] = []
            var xfs: [Record] = []
            var fontRecords: [Record] = []
            var nameRecords: [Record] = []
            var externSheets: [(book: Int, first: Int, last: Int)] = []
            for record in globals {
                switch record.type {
                case 0x22: usesMacDates = record.word(0) == 1
                case 0x31: fontRecords.append(record)
                case 0x41E: formats[record.word(0)] = record.text(at: 4, length: record.word(2)).text
                case 0xE0: xfs.append(record)
                case 0x92:
                    for index in 0..<min(56, record.word(0)) {
                        palette[8 + index] = String(
                            format: "FF%02X%02X%02X", record.byte(2 + index * 4), record.byte(3 + index * 4),
                            record.byte(4 + index * 4))
                    }
                case 0x85:
                    bounds.append((record.long(0), record.text(at: 7, length: record.byte(6)).text, record.byte(4) & 3, record.byte(5)))
                case 0xFC: strings = sharedStrings(record)
                case 0x1AE:
                    books.append((record.count == 4 && record.word(2) == 0x0401, []))
                case 0x23:
                    if !books.isEmpty {
                        books[books.count - 1].names.append(record.text(at: 7, length: record.byte(6)).text)
                    }
                case 0x17:
                    for index in 0..<min(record.word(0), max(0, record.count - 2) / 6) {
                        externSheets.append((record.word(2 + index * 6), record.word(4 + index * 6), record.word(6 + index * 6)))
                    }
                case 0x18: nameRecords.append(record)
                default: break
                }
            }
            fonts = fontRecords.map(font)
            styles = xfs.map(style)
            sheetNames = bounds.map(\.name)
            sheetReferencesBooks = externSheets.map(\.book)
            sheetReferences = externSheets.map { entry in
                guard books.indices.contains(entry.book), books[entry.book].isOwn,
                      entry.first < 0xFFFE, entry.last < 0xFFFE else { return nil }
                return (entry.first, entry.last)
            }
            // Names are spelled before anything reads them, since a formula names them by position.
            names = nameRecords.map { record in
                let flags = record.word(0)
                let text = record.text(at: 14, length: record.byte(3)).text
                return flags & 0x20 != 0 ? "" : text
            }

            var sheets: [Worksheet] = []
            var kept: [Int: Int] = [:]
            for (index, bound) in bounds.enumerated() where bound.kind == 0 {
                var sheet = self.sheet(named: bound.name, at: bound.offset)
                sheet.isHidden = bound.visibility != 0
                sheet.isVeryHidden = bound.visibility == 2
                kept[index] = sheets.count
                sheets.append(sheet)
            }
            guard !sheets.isEmpty else { throw Failure.notAWorkbook }
            if !sheets.contains(where: { !$0.isHidden }) { sheets[0].isHidden = false }

            var workbook = Workbook(sheets: sheets)
            for record in nameRecords {
                let flags = record.word(0)
                let length = record.byte(3), size = record.word(4), scope = record.word(8)
                let name = record.text(at: 14, length: length)
                guard flags & 0x2E == 0, !name.text.isEmpty, size > 0,
                      let formula = formula(in: record, at: name.end, size: size, base: nil) else { continue }
                let owner = scope > 0 ? kept[scope - 1].map { workbook.sheets[$0].id } : nil
                guard scope == 0 || owner != nil else { continue }
                workbook.definedNames.append(DefinedName(name: name.text, formula: formula, scope: owner, isHidden: flags & 1 != 0))
            }
            if keptAsValues { workbook.unsupportedFeatures.record(.formulasAsValues, isPreserved: false) }
            workbook.recalculate()
            return workbook
        }

        /// The shared strings, whose text can run on into continuations with a fresh flags byte each time.
        private func sharedStrings(_ record: Record) -> [String] {
            let breaks = record.breaks
            var upcoming = 0
            var out: [String] = []
            let total = record.long(4)
            out.reserveCapacity(max(0, min(total, record.count / 3)))
            var at = 8
            while out.count < total, at + 3 <= record.count {
                var remaining = record.word(at)
                var flags = record.byte(at + 2)
                at += 3
                var runs = 0, extra = 0
                if flags & 0x08 != 0 {
                    runs = record.word(at)
                    at += 2
                }
                if flags & 0x04 != 0 {
                    extra = max(0, record.long(at))
                    at += 4
                }
                var units: [UInt16] = []
                units.reserveCapacity(remaining)
                while remaining > 0, at < record.count {
                    while upcoming < breaks.count, breaks[upcoming] < at { upcoming += 1 }
                    if upcoming < breaks.count, breaks[upcoming] == at {
                        // Text carried into a continuation restates how wide its characters are.
                        flags = (flags & ~1) | (record.byte(at) & 1)
                        at += 1
                        upcoming += 1
                    }
                    let wide = flags & 1 != 0
                    let limit = upcoming < breaks.count ? breaks[upcoming] : record.count
                    let fits = min(remaining, (limit - at) / (wide ? 2 : 1))
                    guard fits > 0 else { break }
                    for index in 0..<fits { units.append(UInt16(wide ? record.word(at + index * 2) : record.byte(at + index))) }
                    at += fits * (wide ? 2 : 1)
                    remaining -= fits
                }
                at += runs * 4 + extra
                out.append(String(decoding: units, as: UTF16.self))
            }
            return out
        }

        private func font(_ record: Record) -> CellStyle {
            var style = CellStyle.default
            style.fontSize = max(1, Double(record.word(0)) / 20)
            let flags = record.word(2)
            style.isItalic = flags & 0x02 != 0
            style.isStruckThrough = flags & 0x08 != 0
            style.isBold = record.word(6) >= 600
            style.isUnderlined = record.byte(10) != 0
            let color = record.word(4)
            if color != 0x7FFF, let hex = palette[color] { style.textColorHex = hex }
            let name = record.text(at: 15, length: record.byte(14)).text
            if !name.isEmpty { style.fontName = name }
            return style
        }

        private func style(_ record: Record) -> CellStyle {
            // The fifth font is skipped: a file's index 5 is its fifth record.
            var index = record.word(0)
            if index > 4 { index -= 1 }
            var style = fonts.indices.contains(index) ? fonts[index] : CellStyle.default
            style.numberFormat = formats[record.word(2)] ?? NumberFormatPreset.general.code
            let alignment = record.byte(6)
            switch alignment & 7 {
            case 1: style.horizontalAlignment = .leading
            case 2, 6: style.horizontalAlignment = .center
            case 3: style.horizontalAlignment = .trailing
            default: break
            }
            style.wrapsText = alignment & 0x08 != 0
            switch alignment >> 4 & 7 {
            case 0: style.verticalAlignment = .top
            case 1: style.verticalAlignment = .middle
            default: style.verticalAlignment = .bottom
            }
            let pattern = record.long(14) >> 26 & 0x3F
            let fore = record.word(18) & 0x7F
            if pattern == 1, let hex = palette[fore] { style.fillColorHex = hex }
            style.isLocked = record.word(4) & 1 != 0
            return style
        }

        private func style(at index: Int) -> CellStyle {
            styles.indices.contains(index) ? styles[index] : .default
        }

        // MARK: Sheets

        private struct Pending {
            var address: CellAddress
            var record: Record
        }

        private mutating func sheet(named name: String, at offset: Int) -> Worksheet {
            var sheet = Worksheet(name: name)
            let records = self.records(from: offset)
            guard records.first?.type == 0x0809 else { return sheet }
            var lastRow = -1, lastColumn = -1
            var formulas: [Pending] = []
            var shared: [(range: CellRange, record: Record, isArray: Bool)] = []
            var awaitingText: CellAddress?
            var frozen = false
            var pane: (x: Int, y: Int)?

            func put(_ value: CellValue, row: Int, column: Int, xf: Int) {
                guard row < Worksheet.maximumRowCount, column < Worksheet.maximumColumnCount else { return }
                var cell = Cell(value: value)
                cell.style = style(at: xf)
                if usesMacDates, case .number(let serial) = value, CellFormatter.isDateFormat(cell.style.numberFormat) {
                    cell.value = .number(serial + 1_462)
                }
                guard !value.isEmpty || cell.style.fillColorHex != nil else { return }
                sheet.cells[CellAddress(row: row, column: column)] = cell
                if !value.isEmpty {
                    lastRow = max(lastRow, row)
                    lastColumn = max(lastColumn, column)
                }
            }
            func number(_ rk: Int) -> Double {
                var value: Double
                if rk & 2 != 0 {
                    value = Double(Int32(truncatingIfNeeded: rk) >> 2)
                } else {
                    value = Double(bitPattern: UInt64(UInt32(truncatingIfNeeded: rk) & 0xFFFF_FFFC) << 32)
                }
                if rk & 1 != 0 { value /= 100 }
                return value
            }

            for record in records {
                let row = record.word(0), column = record.word(2), xf = record.word(4)
                switch record.type {
                case 0xFD:
                    let index = record.long(6)
                    put(strings.indices.contains(index) ? .text(strings[index]) : .empty, row: row, column: column, xf: xf)
                case 0x204, 0xD6:
                    put(.text(record.text(at: 8, length: record.word(6)).text), row: row, column: column, xf: xf)
                case 0x203:
                    put(.number(record.double(6)), row: row, column: column, xf: xf)
                case 0x27E:
                    put(.number(number(record.long(6))), row: row, column: column, xf: xf)
                case 0xBD:
                    let count = (record.count - 6) / 6
                    for index in 0..<max(0, count) {
                        put(.number(number(record.long(6 + index * 6))), row: row, column: column + index, xf: record.word(4 + index * 6))
                    }
                case 0x201:
                    put(.empty, row: row, column: column, xf: xf)
                case 0xBE:
                    let count = (record.count - 6) / 2
                    for index in 0..<max(0, min(count, 256)) {
                        put(.empty, row: row, column: column + index, xf: record.word(4 + index * 2))
                    }
                case 0x205:
                    let code = record.byte(6)
                    if record.byte(7) == 0 {
                        put(.boolean(code != 0), row: row, column: column, xf: xf)
                    } else {
                        put(.error(XLSReader.error(code)), row: row, column: column, xf: xf)
                    }
                case 0x06:
                    var value = CellValue.empty
                    if record.word(12) == 0xFFFF {
                        switch record.byte(6) {
                        case 0: awaitingText = CellAddress(row: row, column: column)
                        case 1: value = .boolean(record.byte(8) != 0)
                        case 2: value = .error(XLSReader.error(record.byte(8)))
                        default: break
                        }
                    } else {
                        value = .number(record.double(6))
                    }
                    put(value, row: row, column: column, xf: xf)
                    if row < Worksheet.maximumRowCount, column < Worksheet.maximumColumnCount {
                        let address = CellAddress(row: row, column: column)
                        if sheet.cells[address] == nil {
                            var cell = Cell()
                            cell.style = style(at: xf)
                            sheet.cells[address] = cell
                        }
                        lastRow = max(lastRow, row)
                        lastColumn = max(lastColumn, column)
                        formulas.append(Pending(address: address, record: record))
                    }
                case 0x207:
                    if let address = awaitingText {
                        sheet.cells[address]?.value = .text(record.text(at: 2, length: record.word(0)).text)
                        awaitingText = nil
                    }
                case 0x4BC, 0x221:
                    let range = CellRange(
                        start: CellAddress(row: record.word(0), column: record.byte(4)),
                        end: CellAddress(row: record.word(2), column: record.byte(5)))
                    shared.append((range, record, record.type == 0x221))
                case 0xE5:
                    for index in 0..<min(record.word(0), max(0, record.count - 2) / 8) {
                        let at = 2 + index * 8
                        sheet.mergedRanges.append(CellRange(
                            start: CellAddress(row: record.word(at), column: record.word(at + 4)),
                            end: CellAddress(row: record.word(at + 2), column: record.word(at + 6))))
                    }
                case 0x208:
                    let height = record.word(6), flags = record.word(12)
                    if flags & 0x20 != 0 { sheet.hiddenRows.insert(row) }
                    if flags & 0x40 != 0, height & 0x8000 == 0, height > 0 {
                        sheet.rowHeights[row] = Double(height & 0x7FFF) / 20
                    }
                case 0x7D:
                    let first = record.word(0), last = min(record.word(2), 255)
                    let width = Worksheet.columnWidthPoints(characters: Double(record.word(4)) / 256)
                    guard first <= last else { break }
                    for index in first...last {
                        sheet.columnWidths[index] = width
                        if record.word(8) & 1 != 0 { sheet.hiddenColumns.insert(index) }
                    }
                case 0x23E:
                    let flags = record.word(0)
                    sheet.showsGridLines = flags & 0x02 != 0
                    frozen = flags & 0x08 != 0
                case 0x41:
                    pane = (record.word(0), record.word(2))
                default:
                    break
                }
            }

            for pending in formulas {
                let record = pending.record
                let size = record.word(20)
                var text: String?
                var extent: ArrayExtent?
                var isCovered = false
                if size >= 5, record.byte(22) == 0x01 {
                    // The formula is kept once for a block of cells, under its first.
                    let anchor = CellAddress(row: record.word(23), column: record.word(25))
                    if let entry = shared.first(where: { $0.range.start == anchor && $0.range.contains(pending.address) }) {
                        if entry.isArray {
                            isCovered = pending.address != anchor
                            extent = ArrayExtent(rows: entry.range.rowRange.count, columns: entry.range.columnRange.count)
                            text = formula(in: entry.record, at: 14, size: entry.record.word(12), base: anchor)
                        } else {
                            text = formula(in: entry.record, at: 10, size: entry.record.word(8), base: pending.address)
                        }
                    }
                } else {
                    text = formula(in: record, at: 22, size: size, base: pending.address)
                }
                if isCovered {
                    sheet.cells[pending.address]?.isSpilled = true
                } else if let text {
                    sheet.cells[pending.address]?.formula = text
                    if let extent { sheet.cells[pending.address]?.arrayExtent = extent }
                } else {
                    keptAsValues = true
                }
            }

            for merge in sheet.mergedRanges
            where merge.end.row < Worksheet.maximumRowCount && merge.end.column < Worksheet.maximumColumnCount {
                lastRow = max(lastRow, merge.end.row)
                lastColumn = max(lastColumn, merge.end.column)
            }
            // Columns sized far past the last cell are a file's default, not the sheet's extent.
            sheet.rowCount = min(Worksheet.maximumRowCount, max(Worksheet.defaultRowCount, lastRow + 1))
            sheet.columnCount = min(Worksheet.maximumColumnCount, max(Worksheet.defaultColumnCount, lastColumn + 1))
            sheet.columnWidths = sheet.columnWidths.filter { $0.key < sheet.columnCount }
            sheet.hiddenColumns = sheet.hiddenColumns.filter { $0 < sheet.columnCount }
            sheet.rowHeights = sheet.rowHeights.filter { $0.key < sheet.rowCount }
            sheet.hiddenRows = sheet.hiddenRows.filter { $0 < sheet.rowCount }
            sheet.mergedRanges = sheet.mergedRanges.filter { $0.end.row < sheet.rowCount && $0.end.column < sheet.columnCount }
            if frozen, let pane {
                sheet.frozenColumns = min(pane.x, sheet.columnCount - 1)
                sheet.frozenRows = min(pane.y, sheet.rowCount - 1)
            }
            return sheet
        }

        // MARK: Formulas

        private func arrayLiteral(in record: Record, at offset: inout Int, wide: Bool) -> String? {
            guard offset + (wide ? 8 : 3) <= record.count else { return nil }
            let columns = wide ? record.long(offset + 4) : record.byte(offset) + 1
            let rows = wide ? record.long(offset) : record.word(offset + 1) + 1
            offset += wide ? 8 : 3
            guard (1...Worksheet.maximumColumnCount).contains(columns), (1...Worksheet.maximumRowCount).contains(rows),
                  rows <= (record.count - offset) / (wide ? 2 : 4) / columns else { return nil }
            var text = "{"
            for index in 0..<(columns * rows) {
                if index > 0 { text += index % columns == 0 ? ";" : "," }
                let kind = record.byte(offset)
                offset += 1
                switch (wide, kind) {
                case (false, 2), (true, 1):
                    let length = record.word(offset)
                    let flags = wide ? 1 : record.byte(offset + 2)
                    offset += wide ? 2 : 3
                    let end = offset + length * (flags + 1)
                    guard flags <= 1, end <= record.count else { return nil }
                    let value: String
                    if wide {
                        guard let string = String(bytes: record.data[offset..<end], encoding: .utf16LittleEndian) else { return nil }
                        value = string
                    } else {
                        value = record.text(at: offset - 1, length: length).text
                    }
                    text += "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                    offset = end
                case (false, 1), (true, 0):
                    let value = record.double(offset)
                    guard value.isFinite else { return nil }
                    text += value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
                    offset += 8
                case (false, 4), (true, 2):
                    guard record.byte(offset) <= 1 else { return nil }
                    text += record.byte(offset) == 1 ? "TRUE" : "FALSE"
                    offset += wide ? 1 : 8
                case (false, 16):
                    text += XLSReader.error(record.byte(offset)).rawValue
                    offset += 8
                default: return nil
                }
                guard offset <= record.count else { return nil }
            }
            return text + "}"
        }

        /// The tokens at `start` as a formula's text, or nil when they hold something Tables doesn't write.
        func formula(in record: Record, at start: Int, size: Int, base: CellAddress?, wide: Bool = false,
                     name: ((Int) -> String?)? = nil) -> String? {
            var stack: [String] = []
            var at = start
            let end = start + size
            guard end <= record.count else { return nil }
            var extra = end

            let rowBytes = wide ? 4 : 2
            let lastColumn = wide ? 0x3FFF : 0xFF
            let lastRow = wide ? 0xFFFFF : 0xFFFF
            func rowNumber(_ index: Int) -> Int { wide ? record.long(index) : record.word(index) }
            func columnName(_ index: Int) -> String { CellAddress.columnName(index) }
            func cell(row: Int, column: Int, relative: Bool) -> String? {
                guard (0...lastRow).contains(row) else { return nil }
                var r = row, c = column & lastColumn
                let rowRelative = column & 0x8000 != 0, columnRelative = column & 0x4000 != 0
                if relative {
                    guard let base else { return nil }
                    if rowRelative { r = (base.row + row) & lastRow }
                    if columnRelative { c = (base.column + c) & lastColumn }
                }
                return (columnRelative ? "" : "$") + columnName(c) + (rowRelative ? "" : "$") + String(r + 1)
            }
            func area(_ offset: Int, relative: Bool) -> String? {
                let top = rowNumber(offset), bottom = rowNumber(offset + rowBytes)
                let left = record.word(offset + 2 * rowBytes), right = record.word(offset + 2 * rowBytes + 2)
                if !relative, top == 0, bottom == lastRow {
                    return (left & 0x4000 != 0 ? "" : "$") + columnName(left & lastColumn) + ":"
                        + (right & 0x4000 != 0 ? "" : "$") + columnName(right & lastColumn)
                }
                if !relative, left & lastColumn == 0, right & lastColumn == lastColumn {
                    return (left & 0x8000 != 0 ? "" : "$") + String(top + 1) + ":" + (right & 0x8000 != 0 ? "" : "$") + String(bottom + 1)
                }
                guard let first = cell(row: top, column: left, relative: relative),
                      let last = cell(row: bottom, column: right, relative: relative) else { return nil }
                return first + ":" + last
            }
            func sheetPrefix(_ index: Int) -> String? {
                guard sheetReferences.indices.contains(index), let span = sheetReferences[index],
                      sheetNames.indices.contains(span.first), sheetNames.indices.contains(span.last) else { return nil }
                func quoted(_ name: String) -> String {
                    CellAddress(a1: name) == nil && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && !(name.first?.isNumber ?? true)
                        ? name : "'" + name.replacingOccurrences(of: "'", with: "''") + "'"
                }
                if span.first == span.last { return quoted(sheetNames[span.first]) + "!" }
                let joined = sheetNames[span.first] + ":" + sheetNames[span.last]
                return (joined.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == ":" } ? joined
                    : "'" + joined.replacingOccurrences(of: "'", with: "''") + "'") + "!"
            }
            func call(_ name: String, _ count: Int) -> Bool {
                guard stack.count >= count else { return false }
                let arguments = stack.suffix(count)
                stack.removeLast(count)
                stack.append(name + "(" + arguments.joined(separator: ",") + ")")
                return true
            }

            let binary: [Int: String] = [
                0x03: "+", 0x04: "-", 0x05: "*", 0x06: "/", 0x07: "^", 0x08: "&", 0x09: "<", 0x0A: "<=",
                0x0B: "=", 0x0C: ">=", 0x0D: ">", 0x0E: "<>", 0x0F: " ", 0x10: ",", 0x11: ":",
            ]
            while at < end {
                let token = record.byte(at)
                let kind = token >= 0x20 ? (token & 0x1F) | 0x20 : token
                at += 1
                switch kind {
                case 0x03...0x11:
                    guard stack.count >= 2, let symbol = binary[kind] else { return nil }
                    let right = stack.removeLast(), left = stack.removeLast()
                    stack.append(left + symbol + right)
                case 0x12:
                    guard let operand = stack.popLast() else { return nil }
                    stack.append("+" + operand)
                case 0x13:
                    guard let operand = stack.popLast() else { return nil }
                    stack.append("-" + operand)
                case 0x14:
                    guard let operand = stack.popLast() else { return nil }
                    stack.append(operand + "%")
                case 0x15:
                    guard let operand = stack.popLast() else { return nil }
                    stack.append("(" + operand + ")")
                case 0x16:
                    stack.append("")
                case 0x17:
                    if wide {
                        let length = record.word(at)
                        at += 2
                        guard length <= (end - at) / 2, at <= end,
                              let value = String(bytes: record.data[at..<(at + 2 * length)], encoding: .utf16LittleEndian)
                        else { return nil }
                        stack.append("\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
                        at += 2 * length
                        continue
                    }
                    let read = record.text(at: at + 1, length: record.byte(at))
                    stack.append("\"" + read.text.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
                    at = read.end
                case 0x19:
                    let flags = record.byte(at), data = record.word(at + 1)
                    at += 3
                    if flags & 0x04 != 0 { at += (data + 1) * 2 }
                    if flags & 0x10 != 0, !call("SUM", 1) { return nil }
                case 0x1C:
                    stack.append(XLSReader.error(record.byte(at)).rawValue)
                    at += 1
                case 0x1D:
                    stack.append(record.byte(at) != 0 ? "TRUE" : "FALSE")
                    at += 1
                case 0x1E:
                    stack.append(String(record.word(at)))
                    at += 2
                case 0x1F:
                    let value = record.double(at)
                    guard value.isFinite else { return nil }
                    stack.append(value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value))
                    at += 8
                case 0x20:
                    at += wide ? 14 : 7
                    guard at <= end, let literal = arrayLiteral(in: record, at: &extra, wide: wide) else { return nil }
                    stack.append(literal)
                case 0x21:
                    let index = record.word(at)
                    at += 2
                    guard let function = XLSReader.functions[index], function.count >= 0,
                          call(function.name, function.count) else { return nil }
                case 0x22:
                    let count = record.byte(at) & 0x7F, index = record.word(at + 1)
                    guard index < 0x8000 else { return nil }
                    at += 3
                    if index == 255 {
                        // An add-in's function, named by the first of its arguments.
                        guard count >= 1, stack.count >= count else { return nil }
                        let name = stack[stack.count - count]
                        stack.remove(at: stack.count - count)
                        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }),
                              call(name.uppercased(), count - 1) else { return nil }
                    } else {
                        guard let function = XLSReader.functions[index], call(function.name, count) else { return nil }
                    }
                case 0x23:
                    let index = wide ? record.long(at) : record.word(at)
                    at += 4
                    guard index >= 1 else { return nil }
                    if wide {
                        guard let text = name?(index - 1) else { return nil }
                        stack.append(text)
                    } else {
                        guard index <= names.count, !names[index - 1].isEmpty else { return nil }
                        stack.append(names[index - 1])
                    }
                case 0x24, 0x2C:
                    guard let text = cell(row: rowNumber(at), column: record.word(at + rowBytes), relative: kind == 0x2C) else { return nil }
                    stack.append(text)
                    at += rowBytes + 2
                case 0x25, 0x2D:
                    guard let text = area(at, relative: kind == 0x2D) else { return nil }
                    stack.append(text)
                    at += 2 * rowBytes + 4
                case 0x26, 0x27, 0x28:
                    if kind == 0x26 {
                        let count = wide ? record.long(extra) : record.word(extra)
                        let width = wide ? 16 : 8
                        extra += wide ? 4 : 2
                        extra = count >= 0 && count <= (record.count - extra) / width ? extra + count * width : record.count
                    }
                    at += 6
                case 0x29, 0x2E, 0x2F:
                    at += 2
                case 0x2A:
                    stack.append("#REF!")
                    at += rowBytes + 2
                case 0x2B:
                    stack.append("#REF!")
                    at += 2 * rowBytes + 4
                case 0x39:
                    let reference = record.word(at), index = record.word(at + 2)
                    at += 6
                    guard reference < sheetReferencesBooks.count else { return nil }
                    let book = sheetReferencesBooks[reference]
                    guard books.indices.contains(book), index >= 1, index <= books[book].names.count else { return nil }
                    stack.append(books[book].names[index - 1])
                case 0x3A:
                    guard let prefix = sheetPrefix(record.word(at)),
                          let text = cell(row: rowNumber(at + 2), column: record.word(at + 2 + rowBytes), relative: false) else { return nil }
                    stack.append(prefix + text)
                    at += rowBytes + 4
                case 0x3B:
                    guard let prefix = sheetPrefix(record.word(at)), let text = area(at + 2, relative: false) else { return nil }
                    stack.append(prefix + text)
                    at += 2 * rowBytes + 6
                case 0x3C:
                    stack.append("#REF!")
                    at += rowBytes + 4
                case 0x3D:
                    stack.append("#REF!")
                    at += 2 * rowBytes + 6
                default:
                    return nil
                }
            }
            guard at == end, stack.count == 1, let text = stack.first, !text.isEmpty,
                  (try? FormulaParser.parse(text)) != nil else { return nil }
            return text
        }
    }

    // MARK: - Tables

    static func error(_ code: Int) -> CellError {
        switch code {
        case 0x00: return .nullError
        case 0x07: return .divideByZero
        case 0x0F: return .valueError
        case 0x17: return .referenceError
        case 0x1D: return .nameError
        case 0x24: return .numberError
        default: return .notAvailable
        }
    }

    private static let defaultPalette: [Int: String] = {
        let colors = [
            "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
            "800000", "008000", "000080", "808000", "800080", "008080", "C0C0C0", "808080",
            "9999FF", "993366", "FFFFCC", "CCFFFF", "660066", "FF8080", "0066CC", "CCCCFF",
            "000080", "FF00FF", "FFFF00", "00FFFF", "800080", "800000", "008080", "0000FF",
            "00CCFF", "CCFFFF", "CCFFCC", "FFFF99", "99CCFF", "FF99CC", "CC99FF", "FFCC99",
            "3366FF", "33CCCC", "99CC00", "FFCC00", "FF9900", "FF6600", "666699", "969696",
            "003366", "339966", "003300", "333300", "993300", "993366", "333399", "333333",
        ]
        var palette: [Int: String] = [:]
        for (index, color) in colors.enumerated() { palette[8 + index] = "FF" + color }
        for index in 0..<8 { palette[index] = "FF" + colors[index] }
        return palette
    }()

    /// The functions the format numbers, with how many arguments the ones of fixed length take.
    private static let functions: [Int: (name: String, count: Int)] = {
        let list: [(Int, String, Int)] = [
            (0, "COUNT", -1), (1, "IF", -1), (2, "ISNA", 1), (3, "ISERROR", 1), (4, "SUM", -1), (5, "AVERAGE", -1),
            (6, "MIN", -1), (7, "MAX", -1), (8, "ROW", -1), (9, "COLUMN", -1), (10, "NA", 0), (11, "NPV", -1),
            (12, "STDEV", -1), (13, "DOLLAR", -1), (14, "FIXED", -1), (15, "SIN", 1), (16, "COS", 1), (17, "TAN", 1),
            (18, "ATAN", 1), (19, "PI", 0), (20, "SQRT", 1), (21, "EXP", 1), (22, "LN", 1), (23, "LOG10", 1),
            (24, "ABS", 1), (25, "INT", 1), (26, "SIGN", 1), (27, "ROUND", 2), (28, "LOOKUP", -1), (29, "INDEX", -1),
            (30, "REPT", 2), (31, "MID", 3), (32, "LEN", 1), (33, "VALUE", 1), (34, "TRUE", 0), (35, "FALSE", 0),
            (36, "AND", -1), (37, "OR", -1), (38, "NOT", 1), (39, "MOD", 2), (40, "DCOUNT", 3), (41, "DSUM", 3),
            (42, "DAVERAGE", 3), (43, "DMIN", 3), (44, "DMAX", 3), (45, "DSTDEV", 3), (46, "VAR", -1), (47, "DVAR", 3),
            (48, "TEXT", 2), (49, "LINEST", -1), (50, "TREND", -1), (51, "LOGEST", -1), (52, "GROWTH", -1),
            (56, "PV", -1), (57, "FV", -1), (58, "NPER", -1), (59, "PMT", -1), (60, "RATE", -1), (61, "MIRR", 3),
            (62, "IRR", -1), (63, "RAND", 0), (64, "MATCH", -1), (65, "DATE", 3), (66, "TIME", 3), (67, "DAY", 1),
            (68, "MONTH", 1), (69, "YEAR", 1), (70, "WEEKDAY", -1), (71, "HOUR", 1), (72, "MINUTE", 1), (73, "SECOND", 1),
            (74, "NOW", 0), (75, "AREAS", 1), (76, "ROWS", 1), (77, "COLUMNS", 1), (78, "OFFSET", -1), (82, "SEARCH", -1),
            (83, "TRANSPOSE", 1), (86, "TYPE", 1), (97, "ATAN2", 2), (98, "ASIN", 1), (99, "ACOS", 1), (100, "CHOOSE", -1),
            (101, "HLOOKUP", -1), (102, "VLOOKUP", -1), (105, "ISREF", 1), (109, "LOG", -1), (111, "CHAR", 1),
            (112, "LOWER", 1), (113, "UPPER", 1), (114, "PROPER", 1), (115, "LEFT", -1), (116, "RIGHT", -1),
            (117, "EXACT", 2), (118, "TRIM", 1), (119, "REPLACE", 4), (120, "SUBSTITUTE", -1), (121, "CODE", 1),
            (124, "FIND", -1), (125, "CELL", -1), (126, "ISERR", 1), (127, "ISTEXT", 1), (128, "ISNUMBER", 1),
            (129, "ISBLANK", 1), (130, "T", 1), (131, "N", 1), (140, "DATEVALUE", 1), (141, "TIMEVALUE", 1),
            (142, "SLN", 3), (143, "SYD", 4), (144, "DDB", -1), (148, "INDIRECT", -1), (162, "CLEAN", 1),
            (163, "MDETERM", 1), (164, "MINVERSE", 1), (165, "MMULT", 2), (167, "IPMT", -1), (168, "PPMT", -1),
            (169, "COUNTA", -1), (183, "PRODUCT", -1), (184, "FACT", 1), (189, "DPRODUCT", 3), (190, "ISNONTEXT", 1),
            (193, "STDEVP", -1), (194, "VARP", -1), (195, "DSTDEVP", 3), (196, "DVARP", 3), (197, "TRUNC", -1),
            (198, "ISLOGICAL", 1), (199, "DCOUNTA", 3), (204, "USDOLLAR", -1), (205, "FINDB", -1), (206, "SEARCHB", -1), (207, "REPLACEB", 4),
            (208, "LEFTB", -1), (209, "RIGHTB", -1), (210, "MIDB", 3), (211, "LENB", 1), (212, "ROUNDUP", 2),
            (213, "ROUNDDOWN", 2), (214, "ASC", 1), (215, "DBCS", 1), (216, "RANK", -1), (219, "ADDRESS", -1), (220, "DAYS360", -1), (221, "TODAY", 0),
            (222, "VDB", -1), (227, "MEDIAN", -1), (228, "SUMPRODUCT", -1), (229, "SINH", 1), (230, "COSH", 1),
            (231, "TANH", 1), (232, "ASINH", 1), (233, "ACOSH", 1), (234, "ATANH", 1), (235, "DGET", 3), (244, "INFO", 1),
            (247, "DB", -1), (252, "FREQUENCY", 2), (261, "ERROR.TYPE", 1), (269, "AVEDEV", -1), (270, "BETADIST", -1),
            (271, "GAMMALN", 1), (272, "BETAINV", -1), (273, "BINOMDIST", 4), (274, "CHIDIST", 2), (275, "CHIINV", 2),
            (276, "COMBIN", 2), (277, "CONFIDENCE", 3), (278, "CRITBINOM", 3), (279, "EVEN", 1), (280, "EXPONDIST", 3),
            (281, "FDIST", 3), (282, "FINV", 3), (283, "FISHER", 1), (284, "FISHERINV", 1), (285, "FLOOR", 2),
            (286, "GAMMADIST", 4), (287, "GAMMAINV", 3), (288, "CEILING", 2), (289, "HYPGEOMDIST", 4),
            (290, "LOGNORMDIST", 3), (291, "LOGINV", 3), (292, "NEGBINOMDIST", 3), (293, "NORMDIST", 4),
            (294, "NORMSDIST", 1), (295, "NORMINV", 3), (296, "NORMSINV", 1), (297, "STANDARDIZE", 3), (298, "ODD", 1),
            (299, "PERMUT", 2), (300, "POISSON", 3), (301, "TDIST", 3), (302, "WEIBULL", 4), (303, "SUMXMY2", 2),
            (304, "SUMX2MY2", 2), (305, "SUMX2PY2", 2), (306, "CHITEST", 2), (307, "CORREL", 2), (308, "COVAR", 2),
            (309, "FORECAST", 3), (310, "FTEST", 2), (311, "INTERCEPT", 2), (312, "PEARSON", 2), (313, "RSQ", 2),
            (314, "STEYX", 2), (315, "SLOPE", 2), (316, "TTEST", 4), (317, "PROB", -1), (318, "DEVSQ", -1),
            (319, "GEOMEAN", -1), (320, "HARMEAN", -1), (321, "SUMSQ", -1), (322, "KURT", -1), (323, "SKEW", -1),
            (324, "ZTEST", -1), (325, "LARGE", 2), (326, "SMALL", 2), (327, "QUARTILE", 2), (328, "PERCENTILE", 2),
            (329, "PERCENTRANK", -1), (330, "MODE", -1), (331, "TRIMMEAN", 2), (332, "TINV", 2), (336, "CONCATENATE", -1),
            (337, "POWER", 2), (342, "RADIANS", 1), (343, "DEGREES", 1), (344, "SUBTOTAL", -1), (345, "SUMIF", -1),
            (346, "COUNTIF", 2), (347, "COUNTBLANK", 1), (350, "ISPMT", 4), (351, "DATEDIF", 3), (354, "ROMAN", -1),
            (358, "GETPIVOTDATA", -1), (359, "HYPERLINK", -1), (361, "AVERAGEA", -1), (362, "MAXA", -1),
            (363, "MINA", -1), (364, "STDEVPA", -1), (365, "VARPA", -1), (366, "STDEVA", -1), (367, "VARA", -1),
            (368, "BAHTTEXT", 1), (384, "HEX2BIN", -1), (385, "HEX2DEC", 1), (386, "HEX2OCT", -1),
            (387, "DEC2BIN", -1), (388, "DEC2HEX", -1), (389, "DEC2OCT", -1), (390, "OCT2BIN", -1),
            (391, "OCT2HEX", -1), (392, "OCT2DEC", 1), (393, "BIN2DEC", 1), (394, "BIN2OCT", -1),
            (395, "BIN2HEX", -1), (396, "IMSUB", 2), (397, "IMDIV", 2), (398, "IMPOWER", 2), (399, "IMABS", 1),
            (400, "IMSQRT", 1), (401, "IMLN", 1), (402, "IMLOG2", 1), (403, "IMLOG10", 1), (404, "IMSIN", 1),
            (405, "IMCOS", 1), (406, "IMEXP", 1), (407, "IMARGUMENT", 1), (408, "IMCONJUGATE", 1),
            (409, "IMAGINARY", 1), (410, "IMREAL", 1), (411, "COMPLEX", -1), (412, "IMSUM", -1),
            (413, "IMPRODUCT", -1), (414, "SERIESSUM", 4), (415, "FACTDOUBLE", 1), (416, "SQRTPI", 1),
            (417, "QUOTIENT", 2), (418, "DELTA", -1), (419, "GESTEP", -1), (420, "ISEVEN", 1), (421, "ISODD", 1),
            (422, "MROUND", 2), (423, "ERF", -1), (424, "ERFC", 1), (425, "BESSELJ", 2), (426, "BESSELK", 2),
            (427, "BESSELY", 2), (428, "BESSELI", 2), (429, "XIRR", -1), (430, "XNPV", 3), (431, "PRICEMAT", -1),
            (432, "YIELDMAT", -1), (433, "INTRATE", -1), (434, "RECEIVED", -1), (435, "DISC", -1),
            (436, "PRICEDISC", -1), (437, "YIELDDISC", -1), (438, "TBILLEQ", 3), (439, "TBILLPRICE", 3),
            (440, "TBILLYIELD", 3), (441, "PRICE", -1), (442, "YIELD", -1), (443, "DOLLARDE", 2),
            (444, "DOLLARFR", 2), (445, "NOMINAL", 2), (446, "EFFECT", 2), (447, "CUMPRINC", 6),
            (448, "CUMIPMT", 6), (449, "EDATE", 2), (450, "EOMONTH", 2), (451, "YEARFRAC", -1),
            (452, "COUPDAYBS", -1), (453, "COUPDAYS", -1), (454, "COUPDAYSNC", -1), (455, "COUPNCD", -1),
            (456, "COUPNUM", -1), (457, "COUPPCD", -1), (458, "DURATION", -1), (459, "MDURATION", -1),
            (460, "ODDLPRICE", -1), (461, "ODDLYIELD", -1), (462, "ODDFPRICE", -1), (463, "ODDFYIELD", -1),
            (464, "RANDBETWEEN", 2), (465, "WEEKNUM", -1), (466, "AMORDEGRC", -1), (467, "AMORLINC", -1),
            (469, "ACCRINT", -1), (470, "ACCRINTM", -1), (471, "WORKDAY", -1), (472, "NETWORKDAYS", -1),
            (473, "GCD", -1), (474, "MULTINOMIAL", -1), (475, "LCM", -1), (476, "FVSCHEDULE", 2),
            (480, "IFERROR", 2), (481, "COUNTIFS", -1), (482, "SUMIFS", -1), (483, "AVERAGEIF", -1),
            (484, "AVERAGEIFS", -1),
        ]
        var table: [Int: (name: String, count: Int)] = [:]
        for (index, name, count) in list { table[index] = (name, count) }
        return table
    }()
}
