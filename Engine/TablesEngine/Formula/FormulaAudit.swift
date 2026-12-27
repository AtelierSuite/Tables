import Foundation

/// A cell whose formula or value looks like a mistake.
public struct FormulaProblem: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case numberStoredAsText, inconsistentFormula, omitsAdjacentCells
    }

    public var address: CellAddress
    public var kind: Kind

    public init(address: CellAddress, kind: Kind) {
        self.address = address
        self.kind = kind
    }
}

extension Worksheet {
    /// The cells on this sheet the formula at `address` reads, each range once.
    public func precedents(of address: CellAddress) -> [CellRange] {
        guard let formula = self[address].formula else { return [] }
        var seen = Set<CellRange>()
        return FormulaReferenceScanner.references(in: "=" + formula).compactMap { reference in
            guard reference.sheetName.map({ $0.caseInsensitiveCompare(name) == .orderedSame }) ?? true else { return nil }
            let range = reference.cells.normalized
            return seen.insert(range).inserted ? range : nil
        }
    }

    /// The cells on this sheet whose formulas read `address`, in reading order.
    public func dependents(of address: CellAddress, limit: Int = 500) -> [CellAddress] {
        var found: [CellAddress] = []
        for (other, cell) in cells {
            guard other != address, let formula = cell.formula else { continue }
            let reads = FormulaReferenceScanner.references(in: "=" + formula).contains { reference in
                (reference.sheetName.map { $0.caseInsensitiveCompare(name) == .orderedSame } ?? true)
                    && reference.cells.normalized.contains(address)
            }
            if reads { found.append(other) }
        }
        return Array(found.sorted { ($0.row, $0.column) < ($1.row, $1.column) }.prefix(limit))
    }

    // MARK: Error checking

    /// The likely mistakes among the cells of `range`, in reading order.
    public func formulaProblems(in range: CellRange, limit: Int = 500) -> [FormulaProblem] {
        var problems: [FormulaProblem] = []
        for address in storedAddresses(in: range).sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) {
            guard problems.count < limit else { break }
            if let kind = problem(at: address) { problems.append(FormulaProblem(address: address, kind: kind)) }
        }
        return problems
    }

    public func problem(at address: CellAddress) -> FormulaProblem.Kind? {
        let cell = self[address]
        guard let formula = cell.formula else {
            if case .text(let text) = cell.value, !cell.style.showsCheckbox,
               text.contains(where: \.isNumber), FormulaValueParser.number(from: text, includingDates: false) != nil {
                return .numberStoredAsText
            }
            return nil
        }
        if consistentFormula(at: address).map({ $0 != formula }) ?? false { return .inconsistentFormula }
        if widenedFormula(at: address) != nil { return .omitsAdjacentCells }
        return nil
    }

    /// The formula the cell's neighbours agree it should hold: the one on
    /// either side of it, or above and below, moved over to it, when those
    /// two say the same thing.
    private func consistentFormula(at address: CellAddress) -> String? {
        for (rowStep, columnStep) in [(0, 1), (1, 0)] {
            let before = CellAddress(row: address.row - rowStep, column: address.column - columnStep)
            let after = CellAddress(row: address.row + rowStep, column: address.column + columnStep)
            guard contains(before), contains(after),
                  let first = self[before].formula, let second = self[after].formula else { continue }
            let fromBefore = FormulaReferenceShifter.translated(first, rowDelta: rowStep, columnDelta: columnStep)
            let fromAfter = FormulaReferenceShifter.translated(second, rowDelta: -rowStep, columnDelta: -columnStep)
            if fromBefore == fromAfter { return fromBefore }
        }
        return nil
    }

    private static let summaries: Set<String> = ["SUM", "AVERAGE", "COUNT", "COUNTA", "MIN", "MAX", "PRODUCT"]

    /// For a formula that totals the cells just above or beside it, the same
    /// formula reaching the numbers next to those cells that it leaves out.
    private func widenedFormula(at address: CellAddress) -> String? {
        guard let formula = self[address].formula, let node = try? FormulaParser.parse(formula),
              case .call(let function, let arguments) = node, Self.summaries.contains(function.uppercased()),
              arguments.count == 1, case .range(nil, let start, let end) = arguments[0] else { return nil }
        let box = CellRange(start: start, end: end).normalized
        func isNumber(_ address: CellAddress) -> Bool {
            guard contains(address) else { return false }
            let cell = self[address]
            if case .number = cell.value, cell.formula == nil { return true }
            return false
        }
        var widened = box
        if box.start.column == box.end.column, box.start.column == address.column, box.end.row == address.row - 1 {
            while widened.start.row > 0, isNumber(CellAddress(row: widened.start.row - 1, column: address.column)) {
                widened.start.row -= 1
            }
        } else if box.start.row == box.end.row, box.start.row == address.row, box.end.column == address.column - 1 {
            while widened.start.column > 0, isNumber(CellAddress(row: address.row, column: widened.start.column - 1)) {
                widened.start.column -= 1
            }
        }
        guard widened != box else { return nil }
        return "\(function)(\(widened.start.a1):\(widened.end.a1))"
    }

    /// Puts a problem right: the text becomes the number it spells, the
    /// formula the one its neighbours hold, or the total takes in the cells
    /// it left out. False when the cell no longer has the problem.
    @discardableResult
    public mutating func fix(_ problem: FormulaProblem) -> Bool {
        guard self.problem(at: problem.address) == problem.kind else { return false }
        var cell = self[problem.address]
        switch problem.kind {
        case .numberStoredAsText:
            guard case .text(let text) = cell.value, let number = FormulaValueParser.number(from: text, includingDates: false) else { return false }
            cell.style.hasQuotePrefix = false
            cell.value = .number(number)
        case .inconsistentFormula:
            guard let formula = consistentFormula(at: problem.address) else { return false }
            cell.formula = formula
        case .omitsAdjacentCells:
            guard let formula = widenedFormula(at: problem.address) else { return false }
            cell.formula = formula
        }
        self[problem.address] = cell
        return true
    }
}

/// A formula worked out a piece at a time, the way Excel's Evaluate Formula shows it.
public enum FormulaSteps {
    /// Functions that ask about a cell rather than read what it holds.
    private static let takesReferences: Set<String> = [
        "ROW", "COLUMN", "ROWS", "COLUMNS", "OFFSET", "INDIRECT", "CELL", "ISFORMULA", "FORMULATEXT", "ISREF",
        "AREAS", "SHEET", "SHEETS", "INDEX", "SUBTOTAL", "AGGREGATE", "ISBLANK", "COUNTBLANK",
    ]

    private static let scoped: Set<String> = [
        "LET", "LAMBDA", "MAP", "REDUCE", "SCAN", "BYROW", "BYCOL", "MAKEARRAY", "ISOMITTED",
    ]

    /// The formula as written, then after each piece of it is replaced by
    /// what it comes to, ending with the result. Nil for a formula that
    /// cannot be read.
    public static func steps(
        for formula: String, in workbook: Workbook, sheetIndex: Int, at address: CellAddress, limit: Int = 100
    ) -> [String]? {
        guard formula.hasPrefix("="), var node = try? FormulaParser.parse(String(formula.dropFirst())) else { return nil }
        var steps = [formula]
        func value(of node: FormulaNode) -> CellValue {
            CalculationEngine.preview(formula: text(of: node), in: workbook, sheetIndex: sheetIndex, at: address)
        }
        while steps.count <= limit, let next = reduced(node, isRoot: true, keepsReferences: false, value: value) {
            node = next
            let shown = "=" + text(of: node)
            if shown == steps.last { break }
            steps.append(shown)
        }
        if !isLiteral(node) {
            let result = value(of: node)
            // A formula that comes to a blank cell shows 0, as the cell itself does.
            steps.append("=" + text(of: literal(result) ?? (result == .empty ? .number(0) : node)))
        }
        if let last = steps.last, steps.count > 1 { steps[steps.count - 1] = String(last.dropFirst()) }
        return steps
    }

    private static func isLiteral(_ node: FormulaNode) -> Bool {
        switch node {
        case .number, .text, .boolean, .errorLiteral, .missing: return true
        case .unary("-", .number): return true
        default: return false
        }
    }

    /// A node that is as far worked out as it gets on its own: a value, or
    /// cells handed whole to the function around them.
    private static func isSettled(_ node: FormulaNode) -> Bool {
        if isLiteral(node) { return true }
        switch node {
        case .range, .sheetSpan, .array, .structured, .union, .spill: return true
        default: return false
        }
    }

    private static func literal(_ value: CellValue) -> FormulaNode? {
        switch value {
        case .number(let number): return .number(number)
        case .text(let text): return .text(text)
        case .boolean(let flag): return .boolean(flag)
        case .error(let error): return .errorLiteral(error)
        default: return nil
        }
    }

    /// `node` with its first piece that can be worked out replaced by its
    /// value, or nil when nothing in it is left to work out.
    private static func reduced(
        _ node: FormulaNode, isRoot: Bool, keepsReferences: Bool, value: (FormulaNode) -> CellValue
    ) -> FormulaNode? {
        func whole() -> FormulaNode? { literal(value(node)) }
        switch node {
        case .reference:
            return keepsReferences ? nil : whole()
        case .definedName:
            return nil
        case .unary(let symbol, let operand):
            if isLiteral(node) { return nil }
            if let inner = reduced(operand, isRoot: false, keepsReferences: false, value: value) { return .unary(symbol, inner) }
            return whole()
        case .postfixPercent(let operand):
            if let inner = reduced(operand, isRoot: false, keepsReferences: false, value: value) { return .postfixPercent(inner) }
            return whole()
        case .binary(let symbol, let left, let right):
            if symbol == ":" { return nil }
            if let inner = reduced(left, isRoot: false, keepsReferences: false, value: value) { return .binary(symbol, inner, right) }
            if let inner = reduced(right, isRoot: false, keepsReferences: false, value: value) { return .binary(symbol, left, inner) }
            return whole()
        case .call(let name, let arguments):
            // Names inside these stand for values only the function itself knows.
            if scoped.contains(name.uppercased()) { return whole() }
            let keeps = takesReferences.contains(name.uppercased())
            for (index, argument) in arguments.enumerated() {
                if let inner = reduced(argument, isRoot: false, keepsReferences: keeps, value: value) {
                    var changed = arguments
                    changed[index] = inner
                    return .call(name, changed)
                }
            }
            return whole()
        default:
            return isSettled(node) || !isRoot ? nil : whole()
        }
    }

    private static let precedences: [String: Int] = [
        "=": 1, "<>": 1, "<": 1, ">": 1, "<=": 1, ">=": 1, "&": 2, "+": 3, "-": 3, "*": 4, "/": 4, "^": 5,
    ]

    /// The node written back out as a formula body.
    static func text(of node: FormulaNode) -> String {
        func quoted(_ sheet: String?) -> String {
            guard let sheet else { return "" }
            let plain = sheet.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && sheet.first?.isNumber != true
            return (plain ? sheet : "'" + sheet.replacingOccurrences(of: "'", with: "''") + "'") + "!"
        }
        func operand(_ child: FormulaNode, under symbol: String, isRight: Bool) -> String {
            let written = text(of: child)
            guard case .binary(let inner, _, _) = child, let own = precedences[symbol], let other = precedences[inner] else {
                return written
            }
            return other < own || (other == own && isRight) ? "(" + written + ")" : written
        }
        switch node {
        case .number(let value): return CellValue.plainNumberString(value)
        case .text(let value): return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        case .boolean(let flag): return flag ? "TRUE" : "FALSE"
        case .errorLiteral(let error): return error.rawValue
        case .reference(let sheet, let address): return quoted(sheet) + address.a1
        case .range(let sheet, let start, let end): return quoted(sheet) + start.a1 + ":" + end.a1
        case .sheetSpan(let first, let last, let start, let end):
            let names = "\(first):\(last)".replacingOccurrences(of: "'", with: "''")
            return "'\(names)'!" + start.a1 + (start == end ? "" : ":" + end.a1)
        case .unary(let symbol, let operand):
            if case .binary = operand { return symbol + "(" + text(of: operand) + ")" }
            return symbol + text(of: operand)
        case .binary(let symbol, let left, let right):
            return operand(left, under: symbol, isRight: false) + symbol + operand(right, under: symbol, isRight: true)
        case .postfixPercent(let operand):
            if case .binary = operand { return "(" + text(of: operand) + ")%" }
            return text(of: operand) + "%"
        case .call(let name, let arguments): return name + "(" + arguments.map(text).joined(separator: ",") + ")"
        case .invoke(let callee, let arguments):
            return text(of: callee) + "(" + arguments.map(text).joined(separator: ",") + ")"
        case .array(let rows): return "{" + rows.map { $0.map(text).joined(separator: ",") }.joined(separator: ";") + "}"
        case .definedName(let sheet, let name): return quoted(sheet) + name
        case .missing: return ""
        case .intersect(let inner): return "@" + text(of: inner)
        case .spill(let inner): return text(of: inner) + "#"
        case .structured(let table, let specifier): return (table ?? "") + "[" + specifier + "]"
        case .union(let parts): return "(" + parts.map(text).joined(separator: ",") + ")"
        }
    }
}
