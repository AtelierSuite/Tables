import Foundation

/// Reads an OpenDocument spreadsheet: its sheets, values, formulas, merged
/// cells, hidden and sized rows and columns, and the plain character and
/// fill formatting of its cells. Saving it afterwards makes an `.xlsx`.
public enum ODSReader {
    public struct Failure: Error, Sendable {}

    /// Whether a ZIP package is an OpenDocument spreadsheet rather than an Office one.
    public static func isSpreadsheet(_ entries: [String: Data]) -> Bool {
        if let type = entries["mimetype"] {
            return String(decoding: type, as: UTF8.self).contains("opendocument.spreadsheet")
        }
        return entries["content.xml"] != nil && entries["[Content_Types].xml"] == nil
    }

    public static func workbook(from data: Data) throws -> Workbook {
        try workbook(from: try ZipArchive.entries(in: data))
    }

    static func workbook(from entries: [String: Data], repeatedCellLimit: Int = repeatedCellLimit) throws -> Workbook {
        guard let content = entries["content.xml"], let root = try? XMLLite.parse(content),
              let spreadsheet = root.firstChild(named: "body")?.firstChild(named: "spreadsheet") else {
            throw Failure()
        }
        var styles = Styles()
        if let common = entries["styles.xml"].flatMap({ try? XMLLite.parse($0) }) {
            styles.read(common.firstChild(named: "styles"))
            styles.read(common.firstChild(named: "automatic-styles"))
        }
        styles.read(root.firstChild(named: "automatic-styles"))
        styles.resolve()

        var sheets: [Worksheet] = []
        var budget = repeatedCellLimit
        for table in spreadsheet.children(named: "table") {
            sheets.append(sheet(from: table, styles: styles, position: sheets.count + 1, budget: &budget))
        }
        guard !sheets.isEmpty else { throw Failure() }
        var seen = Set<String>()
        for index in sheets.indices {
            // Names are unique in a workbook, whatever the file says.
            var name = sheets[index].name
            var suffix = 2
            while !seen.insert(name.lowercased()).inserted {
                name = "\(sheets[index].name) \(suffix)"
                suffix += 1
            }
            sheets[index].name = name
        }
        var workbook = Workbook(sheets: sheets)
        workbook.recalculate()
        return workbook
    }

    /// The most cells a workbook is given by repeating the ones a file
    /// writes out, which a few bytes can ask for by the billion.
    static let repeatedCellLimit = 2_000_000

    // MARK: - Styles

    private struct Styles {
        var cells: [String: CellStyle] = [:]
        var columnWidths: [String: Double] = [:]
        var rowHeights: [String: Double] = [:]
        /// The number format each data style comes to, by its name.
        var formats: [String: String] = [:]
        var positiveStyles: [String: String] = [:]
        private var parents: [String: String] = [:]
        private var dataStyles: [String: String] = [:]
        /// Cell styles as the file wrote them, until every one a style may inherit from is read.
        private var pending: [String: XMLElement] = [:]

        mutating func read(_ container: XMLElement?) {
            guard let container else { return }
            for element in container.children {
                guard let name = element.attribute("name") else { continue }
                switch element.name {
                case "number-style", "percentage-style", "currency-style", "date-style", "time-style":
                    formats[name] = ODSReader.format(of: element)
                    for map in element.children(named: "map")
                    where map.attribute("condition")?.replacingOccurrences(of: " ", with: "") == "value()>=0" {
                        positiveStyles[name] = map.attribute("apply-style-name")
                    }
                case "style":
                    readStyle(element, named: name)
                default:
                    break
                }
            }
        }

        private mutating func readStyle(_ element: XMLElement, named name: String) {
            switch element.attribute("family") {
            case "table-column":
                if let width = element.firstChild(named: "table-column-properties")?.attribute("column-width")
                    .flatMap(ODSReader.points) {
                    columnWidths[name] = width
                }
            case "table-row":
                let properties = element.firstChild(named: "table-row-properties")
                if properties?.attribute("use-optimal-row-height") != "true",
                   let height = properties?.attribute("row-height").flatMap(ODSReader.points) {
                    rowHeights[name] = height
                }
            case "table-cell":
                if let parent = element.attribute("parent-style-name") { parents[name] = parent }
                if let data = element.attribute("data-style-name") { dataStyles[name] = data }
                pending[name] = element
                cells[name] = nil
            default:
                break
            }
        }

        /// Works out every cell style from the one it inherits, wherever in the file that one was.
        mutating func resolve() {
            for (name, positive) in positiveStyles {
                if let first = formats[positive], let negative = formats[name] { formats[name] = first + ";" + negative }
            }
            for name in pending.keys.sorted() { _ = resolved(name, depth: 0) }
            pending = [:]
        }

        private mutating func resolved(_ name: String, depth: Int) -> CellStyle? {
            if let style = cells[name] { return style }
            guard let element = pending[name], depth < 32 else { return nil }
            // Out of the way first, so that styles inheriting in a circle end.
            pending[name] = nil
            var style = element.attribute("parent-style-name").flatMap { resolved($0, depth: depth + 1) } ?? CellStyle.default
            if let text = element.firstChild(named: "text-properties") {
                if let weight = text.attribute("font-weight") { style.isBold = weight == "bold" || (Int(weight) ?? 0) >= 600 }
                if let slant = text.attribute("font-style") { style.isItalic = slant != "normal" }
                if let underline = text.attribute("text-underline-style") { style.isUnderlined = underline != "none" }
                if let strike = text.attribute("text-line-through-style") { style.isStruckThrough = strike != "none" }
                if let size = text.attribute("font-size").flatMap(ODSReader.points), size > 0 { style.fontSize = size }
                if let color = text.attribute("color").flatMap(ODSReader.color) { style.textColorHex = color }
            }
            if let cell = element.firstChild(named: "table-cell-properties") {
                if let fill = cell.attribute("background-color") { style.fillColorHex = ODSReader.color(fill) }
                if cell.attribute("wrap-option") == "wrap" { style.wrapsText = true }
                switch cell.attribute("vertical-align") {
                case "top": style.verticalAlignment = .top
                case "bottom": style.verticalAlignment = .bottom
                case "middle": style.verticalAlignment = .middle
                default: break
                }
            }
            switch element.firstChild(named: "paragraph-properties")?.attribute("text-align") {
            case "start", "left": style.horizontalAlignment = .leading
            case "center": style.horizontalAlignment = .center
            case "end", "right": style.horizontalAlignment = .trailing
            default: break
            }
            cells[name] = style
            return style
        }

        /// The number format a cell style shows its value in, its own or the one it inherits.
        /// A cell style with the number format it shows values in.
        func style(ofCellsStyled name: String) -> CellStyle? {
            guard var style = cells[name] else { return nil }
            if let format = format(ofCellStyle: name) { style.numberFormat = format }
            return style
        }

        func format(ofCellStyle name: String) -> String? {
            var current: String? = name
            var steps = 0
            while let style = current, steps < 16 {
                if let data = dataStyles[style] { return formats[data] }
                current = parents[style]
                steps += 1
            }
            return nil
        }
    }

    /// A length such as `2.258cm` in points.
    private static func points(_ text: String) -> Double? {
        let units: [(String, Double)] = [("cm", 72 / 2.54), ("mm", 72 / 25.4), ("in", 72), ("pt", 1), ("pc", 12), ("px", 0.75)]
        for (suffix, scale) in units where text.hasSuffix(suffix) {
            return Double(text.dropLast(suffix.count)).map { $0 * scale }
        }
        return Double(text)
    }

    private static func color(_ text: String) -> String? {
        guard text.hasPrefix("#"), text.count == 7 else { return nil }
        return "FF" + text.dropFirst().uppercased()
    }

    /// A count a file gives, kept to what a sheet or a cell can hold.
    private static func count(_ text: String?, atLeast least: Int = 1, atMost most: Int) -> Int {
        min(most, max(least, text.flatMap(Int.init) ?? least))
    }

    /// A data style as a number format code.
    private static func format(of element: XMLElement) -> String {
        var code = ""
        for part in element.children {
            switch part.name {
            case "number":
                let places = count(part.attribute("decimal-places"), atLeast: 0, atMost: 30)
                let whole = count(part.attribute("min-integer-digits"), atMost: 30)
                var digits = String(repeating: "0", count: whole)
                if part.attribute("grouping") == "true" { digits = "#,##" + (whole > 1 ? digits : "0") }
                code += digits + (places > 0 ? "." + String(repeating: "0", count: places) : "")
            case "scientific-number":
                let places = part.attribute("decimal-places") == nil
                    ? 2 : count(part.attribute("decimal-places"), atLeast: 0, atMost: 30)
                code += "0" + (places > 0 ? "." + String(repeating: "0", count: places) : "") + "E+00"
            case "fraction":
                code += "# ?/?"
            case "currency-symbol":
                code += part.text.isEmpty ? "$" : (part.text.count == 1 ? part.text : "\"\(part.text)\"")
            case "text":
                code += part.text == "%" ? "%" : part.text.contains { $0.isLetter } ? "\"\(part.text)\"" : part.text
            case "year": code += part.attribute("style") == "long" ? "yyyy" : "yy"
            case "month":
                let long = part.attribute("style") == "long"
                code += part.attribute("textual") == "true" ? (long ? "mmmm" : "mmm") : (long ? "mm" : "m")
            case "day": code += part.attribute("style") == "long" ? "dd" : "d"
            case "day-of-week": code += part.attribute("style") == "long" ? "dddd" : "ddd"
            case "hours":
                let hours = part.attribute("style") == "long" ? "hh" : "h"
                code += element.attribute("truncate-on-overflow") == "false" ? "[h]" : hours
            case "minutes": code += part.attribute("style") == "long" ? "mm" : "m"
            case "seconds":
                let places = count(part.attribute("decimal-places"), atLeast: 0, atMost: 30)
                code += (part.attribute("style") == "long" ? "ss" : "s") + (places > 0 ? "." + String(repeating: "0", count: places) : "")
            case "am-pm": code += "AM/PM"
            default: break
            }
        }
        return code.isEmpty ? NumberFormatPreset.general.code : code
    }

    // MARK: - Sheets

    private static func sheet(from table: XMLElement, styles: Styles, position: Int, budget: inout Int) -> Worksheet {
        var sheet = Worksheet(name: table.attribute("name") ?? Workbook.defaultSheetName(position))
        var columns: [(start: Int, count: Int, style: String?, hidden: Bool, cellStyle: String?)] = []
        var rows: [XMLElement] = []
        var columnIndex = 0
        func gather(_ element: XMLElement) {
            for child in element.children {
                switch child.name {
                case "table-column":
                    let count = Self.count(
                        child.attribute("number-columns-repeated"), atMost: Worksheet.maximumColumnCount)
                    columns.append((
                        columnIndex, count, child.attribute("style-name"),
                        child.attribute("visibility").map { $0 != "visible" } ?? false,
                        child.attribute("default-cell-style-name")))
                    columnIndex = min(Worksheet.maximumColumnCount, columnIndex + count)
                case "table-row":
                    rows.append(child)
                case "table-header-rows", "table-rows", "table-row-group", "table-header-columns", "table-columns",
                     "table-column-group":
                    gather(child)
                default:
                    break
                }
            }
        }
        gather(table)
        // The style a cell with none of its own takes from its column.
        var defaults = [String?](repeating: nil, count: columnIndex)
        for column in columns where column.cellStyle != nil {
            for index in column.start..<min(column.start + column.count, columnIndex) { defaults[index] = column.cellStyle }
        }

        var lastRow = -1
        var lastColumn = -1
        var rowIndex = 0
        for row in rows {
            let repeats = count(row.attribute("number-rows-repeated"), atMost: Worksheet.maximumRowCount)
            guard rowIndex < Worksheet.maximumRowCount else { break }
            let cells = self.cells(in: row, styles: styles, defaults: defaults, budget: &budget)
            let height = row.attribute("style-name").flatMap { styles.rowHeights[$0] }
            let hidden = row.attribute("visibility").map { $0 != "visible" } ?? false
            // A run of identical rows is written once. One with nothing in it
            // only moves the count along, and so does a long run with nothing
            // but formatting, which is how a file paints down to its last row.
            let holdsContent = cells.contains { !$0.cell.value.isEmpty || $0.cell.formula != nil }
            let isFormatted = !cells.isEmpty || height != nil || hidden
            var filled = holdsContent ? min(repeats, Worksheet.maximumRowCount - rowIndex)
                : isFormatted && repeats <= 4_096 ? min(repeats, Worksheet.maximumRowCount - rowIndex) : 0
            if filled > 1, !cells.isEmpty {
                filled = 1 + min(filled - 1, budget / cells.count)
                budget -= (filled - 1) * cells.count
            }
            for offset in 0..<filled {
                let at = rowIndex + offset
                for entry in cells where entry.column < Worksheet.maximumColumnCount {
                    let address = CellAddress(row: at, column: entry.column)
                    sheet.cells[address] = entry.cell
                    if entry.columnSpan > 1 || entry.rowSpan > 1 {
                        sheet.mergedRanges.append(CellRange(start: address, end: CellAddress(
                            row: min(Worksheet.maximumRowCount - 1, at + entry.rowSpan - 1),
                            column: min(Worksheet.maximumColumnCount - 1, entry.column + entry.columnSpan - 1))))
                    }
                    lastColumn = max(lastColumn, entry.column + entry.columnSpan - 1)
                    lastRow = max(lastRow, at + entry.rowSpan - 1)
                }
                if let height { sheet.rowHeights[at] = height }
                if hidden { sheet.hiddenRows.insert(at) }
                if hidden || height != nil { lastRow = max(lastRow, at) }
            }
            rowIndex += repeats
        }

        sheet.rowCount = min(Worksheet.maximumRowCount, max(Worksheet.defaultRowCount, lastRow + 1))
        sheet.columnCount = min(Worksheet.maximumColumnCount, max(Worksheet.defaultColumnCount, lastColumn + 1))
        for column in columns {
            let width = column.style.flatMap { styles.columnWidths[$0] }
            let look = column.cellStyle.flatMap { styles.style(ofCellsStyled: $0) }.flatMap { $0 == .default ? nil : $0 }
            guard width != nil || column.hidden || look != nil else { continue }
            for index in column.start..<min(column.start + column.count, sheet.columnCount) {
                if let width { sheet.columnWidths[index] = width }
                if column.hidden { sheet.hiddenColumns.insert(index) }
                if let look { sheet.columnStyles[index] = look }
            }
        }
        return sheet
    }

    private struct Entry {
        var column: Int
        var cell: Cell
        var columnSpan = 1
        var rowSpan = 1
    }

    /// A row's cells that hold or show something, with repeats written out.
    private static func cells(in row: XMLElement, styles: Styles, defaults: [String?], budget: inout Int) -> [Entry] {
        var entries: [Entry] = []
        var column = 0
        for element in row.children {
            guard element.name == "table-cell" || element.name == "covered-table-cell" else { continue }
            let repeats = count(element.attribute("number-columns-repeated"), atMost: Worksheet.maximumColumnCount)
            defer { column = min(Worksheet.maximumColumnCount, column + repeats) }
            guard element.name == "table-cell", column < Worksheet.maximumColumnCount else { continue }
            let own = element.attribute("style-name")
            let holdsContent = cell(from: element, styleName: nil, inherited: nil, styles: styles) != nil
            // A long run of cells alike in nothing but a fill is a painted row, kept to what a sheet shows.
            let count = min(repeats, holdsContent ? Worksheet.maximumColumnCount - column : 1_024)
            let columnSpan = Self.count(element.attribute("number-columns-spanned"), atMost: Worksheet.maximumColumnCount)
            let rowSpan = Self.count(element.attribute("number-rows-spanned"), atMost: Worksheet.maximumRowCount)
            // Cells of a run differ only in the style their columns lend them.
            var made: [String: Cell?] = [:]
            for offset in 0..<count {
                let inherited = column + offset < defaults.count ? defaults[column + offset] : nil
                let key = inherited ?? ""
                if made[key] == nil {
                    made[key] = .some(cell(from: element, styleName: own ?? inherited, inherited: inherited, styles: styles))
                }
                guard let cell = made[key] ?? nil else { continue }
                if offset > 0 {
                    guard budget > 0 else { break }
                    budget -= 1
                }
                entries.append(Entry(column: column + offset, cell: cell, columnSpan: columnSpan, rowSpan: rowSpan))
            }
        }
        return entries
    }

    /// The cell an element stands for under the style named, or nil for one
    /// that neither holds anything nor looks unlike an empty cell of its column.
    private static func cell(from element: XMLElement, styleName: String?, inherited: String?, styles: Styles) -> Cell? {
        var cell = Cell()
        if let styleName, let style = styles.cells[styleName] { cell.style = style }
        let format = styleName.flatMap(styles.format(ofCellStyle:))

        switch element.attribute("value-type") {
        case "float":
            cell.value = element.attribute("value").flatMap(Double.init).map(CellValue.number) ?? .empty
            if let format { cell.style.numberFormat = format }
        case "percentage":
            cell.value = element.attribute("value").flatMap(Double.init).map(CellValue.number) ?? .empty
            cell.style.numberFormat = format ?? NumberFormatPreset.percent.code
        case "currency":
            cell.value = element.attribute("value").flatMap(Double.init).map(CellValue.number) ?? .empty
            cell.style.numberFormat = format ?? NumberFormatPreset.currency.code
        case "date":
            if let (serial, hasTime) = element.attribute("date-value").flatMap(serial(ofDate:)) {
                cell.value = .number(serial)
                cell.style.numberFormat = format ?? (hasTime ? NumberFormatPreset.dateTime : .date).code
            }
        case "time":
            if let fraction = element.attribute("time-value").flatMap(fraction(ofDuration:)) {
                cell.value = .number(fraction)
                cell.style.numberFormat = format ?? NumberFormatPreset.time.code
            }
        case "boolean":
            cell.value = .boolean(element.attribute("boolean-value") == "true")
        case "string":
            let text = element.attribute("string-value") ?? self.text(of: element)
            cell.value = text.isEmpty ? .empty : .text(text)
        default:
            break
        }
        if let formula = element.attribute("formula").flatMap(translated) {
            cell.formula = formula
        }
        if !cell.value.isEmpty || cell.formula != nil { return cell }
        // An empty cell is kept for its fill, or for looking unlike the column it is in.
        let column = inherited.flatMap { styles.style(ofCellsStyled: $0) } ?? .default
        guard cell.style.fillColorHex != nil ? cell.style != column : column.fillColorHex != nil else { return nil }
        return cell
    }

    /// A cell's paragraphs, one to a line, without the note that may sit beside them.
    private static func text(of element: XMLElement) -> String {
        func flatten(_ node: XMLElement) -> String {
            var out = ""
            for piece in node.pieces {
                switch piece {
                case .text(let text): out += text
                case .element(let child):
                    switch child.name {
                    case "s": out += String(repeating: " ", count: count(child.attribute("c"), atMost: 32_767))
                    case "tab": out += "\t"
                    case "line-break": out += "\n"
                    default: out += flatten(child)
                    }
                }
            }
            return out
        }
        return element.children(named: "p").map(flatten).joined(separator: "\n")
    }

    /// `2024-01-15` or `2024-01-15T18:30:00` as a serial, and whether it names a time.
    private static func serial(ofDate text: String) -> (Double, Bool)? {
        let parts = text.split(separator: "T", maxSplits: 1)
        guard let date = parts.first else { return nil }
        let day = date.split(separator: "-").compactMap { Int($0) }
        guard day.count == 3 else { return nil }
        var serial = FormulaDates.serial(year: day[0], month: day[1], day: day[2])
        guard parts.count > 1 else { return (serial, false) }
        let clock = parts[1].prefix { $0 != "Z" && $0 != "+" && $0 != "-" }.split(separator: ":").compactMap { Double($0) }
        guard clock.count >= 2 else { return (serial, false) }
        serial += (clock[0] * 3_600 + clock[1] * 60 + (clock.count > 2 ? clock[2] : 0)) / 86_400
        return (serial, true)
    }

    /// `PT12H30M15S`, `P1DT2H` or `-PT1H30M` as a fraction of a day.
    static func fraction(ofDuration text: String) -> Double? {
        var body = Substring(text)
        let isNegative = body.hasPrefix("-")
        if isNegative { body = body.dropFirst() }
        guard body.hasPrefix("P") else { return nil }
        var seconds = 0.0
        var number = ""
        var isTime = false
        for character in body.dropFirst() {
            let amount = Double(number) ?? 0
            switch character {
            case "T": isTime = true; number = ""
            case "D" where !isTime: seconds += amount * 86_400; number = ""
            case "W" where !isTime: seconds += amount * 604_800; number = ""
            case "H" where isTime: seconds += amount * 3_600; number = ""
            case "M" where isTime: seconds += amount * 60; number = ""
            case "S" where isTime: seconds += amount; number = ""
            // Months and years have no fixed length.
            case "Y", "M": return nil
            default: number.append(character == "," ? "." : character)
            }
        }
        return (isNegative ? -seconds : seconds) / 86_400
    }

    // MARK: - Formulas

    /// An OpenFormula expression as the formula Tables keeps: references out
    /// of their brackets, and arguments parted by commas.
    static func translated(_ formula: String) -> String? {
        var body = Substring(formula)
        if let equals = body.firstIndex(of: "="), body[..<equals].allSatisfy({ $0.isLetter || $0 == ":" }) {
            body = body[body.index(after: equals)...]
        } else {
            return nil
        }
        var out = ""
        var index = body.startIndex
        var braces = 0
        while index < body.endIndex {
            let character = body[index]
            switch character {
            case "\"":
                // Text passes through as it is, doubled quotes and all.
                var end = body.index(after: index)
                while end < body.endIndex {
                    if body[end] == "\"" {
                        let next = body.index(after: end)
                        if next < body.endIndex, body[next] == "\"" {
                            end = body.index(after: next)
                            continue
                        }
                        break
                    }
                    end = body.index(after: end)
                }
                let stop = end < body.endIndex ? body.index(after: end) : body.endIndex
                out += body[index..<stop]
                index = stop
                continue
            case "[":
                // A bracket inside a quoted sheet name is part of the name.
                var close = body.index(after: index)
                var quoted = false
                while close < body.endIndex, quoted || body[close] != "]" {
                    if body[close] == "'" { quoted.toggle() }
                    close = body.index(after: close)
                }
                guard close < body.endIndex else { return nil }
                out += reference(String(body[body.index(after: index)..<close]))
                index = body.index(after: close)
                continue
            case "C", "O":
                // Functions newer than the format are spelled with their maker's name in front.
                let rest = body[index...]
                let isWord = out.last.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." } ?? false
                if !isWord, let maker = ["COM.MICROSOFT.", "ORG.OPENOFFICE."].first(where: rest.hasPrefix) {
                    index = body.index(index, offsetBy: maker.count)
                    continue
                }
                out.append(character)
            case "{":
                braces += 1
                out.append(character)
            case "}":
                braces -= 1
                out.append(character)
            case ";":
                out.append(",")
            case "|":
                out.append(braces > 0 ? ";" : "|")
            default:
                out.append(character)
            }
            index = body.index(after: index)
        }
        return out
    }

    /// `.A1`, `.A1:.B2`, `$Sheet1.A1` or `$'My Sheet'.A1:.B2` as Tables writes them.
    private static func reference(_ text: String) -> String {
        func split(_ part: Substring) -> (sheet: String?, cell: String) {
            // The sheet ends at the last dot outside quotes.
            var quoted = false
            var dot: Substring.Index?
            for index in part.indices {
                if part[index] == "'" { quoted.toggle() }
                if part[index] == ".", !quoted { dot = index }
            }
            guard let dot else { return (nil, String(part)) }
            var sheet = String(part[..<dot])
            if sheet.hasPrefix("$") { sheet.removeFirst() }
            return (sheet.isEmpty ? nil : sheet, String(part[part.index(after: dot)...]))
        }
        var quoted = false
        var colon: String.Index?
        for index in text.indices {
            if text[index] == "'" { quoted.toggle() }
            if text[index] == ":", !quoted { colon = index }
        }
        let first = split(colon.map { text[..<$0] } ?? text[...])
        let second = colon.map { split(text[text.index(after: $0)...]) }
        var out = first.sheet.map { $0 + "!" } ?? ""
        if let from = first.sheet, let to = second?.sheet, to != from {
            // A range across sheets names both before the cells.
            func bare(_ name: String) -> String {
                name.hasPrefix("'") && name.hasSuffix("'") && name.count >= 2 ? String(name.dropFirst().dropLast()) : name
            }
            let quoted = from.hasPrefix("'") || to.hasPrefix("'")
            out = (quoted ? "'" : "") + bare(from) + ":" + bare(to) + (quoted ? "'" : "") + "!"
        }
        out += first.cell
        if let second { out += ":" + second.cell }
        return out
    }
}
