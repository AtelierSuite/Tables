import Foundation

struct ExternalFormula {
    let body: String
    let references: [FormulaReferenceScanner.Reference]

    init?(_ formula: String) {
        guard formula.contains("["), formula.contains("!"),
              let tokens = try? FormulaLexer.tokenizeWithOffsets(formula) else { return nil }
        var characters = Array(formula)
        for i in tokens.indices.reversed() where i + 2 < tokens.count {
            guard case .bracket(let index) = tokens[i].token, Int(index) != nil,
                  case .identifier(let name) = tokens[i + 1].token, tokens[i + 2].token == .bang else { continue }
            characters.replaceSubrange(tokens[i].range.lowerBound..<tokens[i + 1].range.upperBound,
                                       with: "'[\(index)]\(name)'")
        }
        body = String(characters)
        references = FormulaReferenceScanner.references(in: "=" + body).filter {
            $0.sheetName?.hasPrefix("[") == true
        }
        if references.isEmpty { return nil }
    }
}

struct ExternalWorkbook {
    typealias Values = [String: [CellAddress: CellValue]]
    let path: String
    let fileName: String
    let root: XMLElement
    let book: XMLElement
    let names: [String]
    let prefix: String

    init?(_ package: PreservedPackage, index: Int) {
        typealias Parts = XLSXReader.PackagePreservation
        let path = package.externalLinkPaths[index]
        guard let data = package.parts[path], let root = try? XMLLite.parse(data),
              let book = root.firstChild(named: "externalBook"), let id = book.attribute("id"),
              let sheets = book.firstChild(named: "sheetNames")?.children(named: "sheetName"),
              let link = Parts.relationships(in: package.parts[Parts.relationshipsPath(for: path)]).first(where: {
                  $0.id == id && $0.type.hasSuffix("/externalLinkPath") && $0.targetMode == "External"
              }),
              let last = link.target.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { return nil }
        self.path = path
        self.root = root
        self.book = book
        fileName = String(last).removingPercentEncoding ?? String(last)
        prefix = "[\(index + 1)]"
        names = sheets.compactMap { $0.attribute("val") }
        guard names.count == sheets.count, Set(names.map { $0.lowercased() }).count == names.count else { return nil }
    }

    static func cachedValues(_ package: PreservedPackage) -> Values {
        var values: Values = [:]
        for index in package.externalLinkPaths.indices {
            guard let link = Self(package, index: index),
                  let data = link.book.firstChild(named: "sheetDataSet") else { continue }
            for sheet in data.children(named: "sheetData") {
                guard let id = sheet.attribute("sheetId").flatMap(Int.init), link.names.indices.contains(id),
                      !["1", "true"].contains(sheet.attribute("refreshError") ?? "") else { continue }
                let key = link.prefix + link.names[id].lowercased()
                for row in sheet.children(named: "row") {
                    for cell in row.children(named: "cell") {
                        guard let ref = cell.attribute("r"), let address = CellAddress(a1: ref) else { continue }
                        let text = cell.firstChild(named: "v")?.text
                        let value: CellValue?
                        switch cell.attribute("t") ?? "n" {
                        case "n": value = text == nil ? .empty : text.flatMap(Double.init).flatMap { $0.isFinite ? .number($0) : nil }
                        case "b": value = text == "1" || text == "true" ? .boolean(true) :
                            (text == "0" || text == "false" ? .boolean(false) : nil)
                        case "e": value = text.flatMap(CellError.init(rawValue:)).map(CellValue.error)
                        case "str": value = .text(text ?? "")
                        default: value = nil
                        }
                        values[key, default: [:]][address] = value
                    }
                }
            }
        }
        return values
    }

    private func element(_ name: String, _ attributes: [String: String]) -> XMLElement {
        let qualified = String(book.qualifiedName.dropLast(book.name.count)) + name
        return XMLElement(name: name, qualifiedName: qualified, attributes: attributes, qualifiedAttributes: attributes)
    }

    private func cachedCell(_ address: CellAddress, _ value: CellValue) -> XMLElement {
        let cell = element("cell", ["r": address.a1])
        let text: String
        switch value {
        case .number(let number): text = String(number)
        case .boolean(let flag): cell.setAttribute("t", "b"); text = flag ? "1" : "0"
        case .text(let string): cell.setAttribute("t", "str"); text = string
        case .error(let error): cell.setAttribute("t", "e"); text = error.ooxmlValue
        case .empty: return cell
        }
        let v = element("v", [:])
        v.setText(text)
        cell.insertChild(v, at: 0)
        return cell
    }

    func updated(from source: Workbook, formulas: [String]) throws -> Data {
        let failed = Workbook.LinkError.unsupported
        var requested: [Int: Set<CellAddress>] = [:]
        var remaining = 1_048_576
        for formula in formulas {
            guard let external = ExternalFormula(formula), (try? FormulaParser.parse(external.body)) != nil else { continue }
            for ref in external.references {
                guard let name = ref.sheetName, name.hasPrefix(prefix) else { continue }
                let target = name.dropFirst(prefix.count).lowercased()
                guard let id = names.firstIndex(where: { $0.lowercased() == target }),
                      ref.cells.cellCount <= remaining else { throw failed }
                remaining -= ref.cells.cellCount
                ref.cells.forEachAddress { requested[id, default: []].insert($0) }
            }
        }
        guard !requested.isEmpty else { throw failed }
        let set = book.firstChild(named: "sheetDataSet") ?? element("sheetDataSet", [:])
        if set.parent == nil {
            let index = book.children.firstIndex { $0.name == "extLst" } ?? book.children.count
            book.insertChild(set, at: index)
        }
        for id in requested.keys.sorted() {
            guard let sheet = source.sheet(named: names[id]), !sheet.isChartSheet,
                  let addresses = requested[id] else { throw failed }
            let data = set.children(named: "sheetData").first { $0.attribute("sheetId") == String(id) }
                ?? element("sheetData", ["sheetId": String(id)])
            if data.parent == nil { set.insertChild(data, at: set.children.count) }
            guard data.children.allSatisfy({ $0.name == "row" }) else { throw failed }
            data.setAttribute("refreshError", nil)
            var rows: [Int: XMLElement] = [:]
            for row in data.children(named: "row") {
                guard let n = row.attribute("r").flatMap(Int.init), n > 0, rows[n] == nil else { throw failed }
                rows[n] = row
            }
            for (r, group) in Dictionary(grouping: addresses, by: { $0.row + 1 }) {
                let row = rows[r] ?? element("row", ["r": String(r)])
                guard row.children.allSatisfy({ $0.name == "cell" }) else { throw failed }
                var cells: [CellAddress: XMLElement] = [:]
                for cell in row.children(named: "cell") {
                    guard let ref = cell.attribute("r"), let a = CellAddress(a1: ref), cells[a] == nil else { throw failed }
                    cells[a] = cell
                }
                for a in group { cells[a] = cachedCell(a, sheet[a].value) }
                let replacement = element("row", row.qualifiedAttributes)
                for a in cells.keys.sorted() {
                    if let cell = cells[a] { replacement.insertChild(cell, at: replacement.children.count) }
                }
                rows[r] = replacement
            }
            let replacement = element("sheetData", data.qualifiedAttributes)
            for r in rows.keys.sorted() {
                if let row = rows[r] { replacement.insertChild(row, at: replacement.children.count) }
            }
            set.replaceChild(data, with: replacement)
        }
        guard let xml = XMLLite.serialize(root) else { throw failed }
        return Data(xml.utf8)
    }
}

extension Workbook {
    public enum LinkError: LocalizedError {
        case unmatched, unsupported
        public var errorDescription: String? {
            switch self {
            case .unmatched: return String(localized: "LinkRefresh.Unmatched", bundle: .engine)
            case .unsupported: return String(localized: "LinkRefresh.Unsupported", bundle: .engine)
            }
        }
    }

    public var hasWorkbookLinks: Bool { !preservedPackage.externalLinkPaths.isEmpty }

    public mutating func refreshLink(fileName: String, data: Data) throws {
        let links = preservedPackage.externalLinkPaths.indices.compactMap { ExternalWorkbook(preservedPackage, index: $0) }
            .filter { $0.fileName.lowercased() == fileName.lowercased() }
        guard links.count == 1, let link = links.first else { throw LinkError.unmatched }
        let source = try WorkbookImport.open(data).workbook
        let formulas = sheets.flatMap { $0.cells.values.compactMap(\.formula) } + definedNames.map(\.formula)
        let updated = try link.updated(from: source, formulas: formulas)
        preservedPackage.parts[link.path] = updated
        calculationMemo = CalculationMemoBox()
        recalculate()
    }
}
