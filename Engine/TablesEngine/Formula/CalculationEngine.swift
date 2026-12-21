import Foundation

/// Recalculates every formula in a workbook, memoizing per-cell results,
/// detecting circular references, and spilling array results into the cells
/// beside them.
public final class CalculationEngine: FormulaContext {
    /// What a recursion guard tracks: a cell, or a defined name being expanded.
    private enum Key: Hashable {
        case cell(sheet: Int, address: CellAddress)
        /// Lowercased, because Excel matches defined names case-insensitively,
        /// paired with the scope the lookup landed in so the same name on two
        /// sheets counts as two definitions.
        case definedName(String, scope: Worksheet.ID?)
    }

    private typealias SpillMap = [Int: [CellAddress: CellRange]]

    private let workbook: Workbook
    private lazy var externalValues = ExternalWorkbook.cachedValues(workbook.preservedPackage)
    private var sheetIndicesByName: [String: Int] = [:]
    /// Each formula's whole result, array and all.
    private var results: [Key: FormulaValue] = [:]
    private var blockedSpills: [Key: Bool] = [:]
    private var evaluating: Set<Key> = []
    private var parseCache: [String: Result<FormulaNode, FormulaParseFailure>] = [:]
    private var activeSheetIndex = 0
    /// Where arrays are taken to have spilled while this pass runs, so a cell
    /// in a spilled range can be read before its formula has been.
    private let hints: SpillMap
    /// For each cell inside a hinted spill, the formula that spills into it.
    private var owners: [Int: [CellAddress: CellAddress]] = [:]
    /// Whether the workbook asks for circular references to be iterated
    /// rather than reported, as Excel's iterative calculation does.
    private let iterates: Bool
    /// Whether this pass ran into a formula that reads its own result.
    private var metCycle = false
    private var usedSavedResult = false
    /// The formulas this pass works out, the rest answering with the value
    /// they hold. Nil when it works out all of them.
    private var dirty: Set<CalculationMemo.Place>?

    private struct FormulaParseFailure: Error { var message: String }

    private init(workbook: Workbook, hints: SpillMap) {
        self.workbook = workbook
        self.hints = hints
        self.iterates = workbook.settings.iteration != nil
        for (index, sheet) in workbook.sheets.enumerated() {
            sheetIndicesByName[sheet.name.lowercased()] = index
        }
        for (sheet, spills) in hints {
            var map: [CellAddress: CellAddress] = [:]
            // Where two hinted spills overlap, the earlier formula owns the cell.
            for (anchor, range) in spills.sorted(by: { $0.key < $1.key }) {
                range.forEachAddress { address in
                    if address != anchor, map[address] == nil { map[address] = anchor }
                }
            }
            owners[sheet] = map
        }
    }

    public convenience init(workbook: Workbook) {
        self.init(workbook: workbook, hints: Self.storedSpills(of: workbook))
    }

    func resolvedReference(_ node: FormulaNode, sheetIndex: Int, at address: CellAddress) -> FormulaReference? {
        let previous = activeSheetIndex
        activeSheetIndex = sheetIndex
        defer { activeSheetIndex = previous }
        return FormulaEvaluator(context: self, currentAddress: address).reference(node)
    }

    private static func storedSpills(of workbook: Workbook) -> SpillMap {
        var map: SpillMap = [:]
        for (index, sheet) in workbook.sheets.enumerated() where !sheet.spills.isEmpty {
            map[index] = sheet.spills
        }
        return map
    }

    /// Returns a copy of the workbook with every formula cell's cached value
    /// refreshed and every array spilled.
    ///
    /// Spilling is settled by repetition: a pass that discovers a new or
    /// resized spill runs again with it known, so formulas reading the
    /// spilled cells see them. A sheet without arrays takes one pass.
    public static func recalculated(_ workbook: Workbook) -> Workbook {
        withLargeStack { recalculatedInPlace(workbook) }
    }

    private static func recalculatedInPlace(_ workbook: Workbook) -> Workbook {
        if let quick = recalculatedWhereChanged(workbook) { return quick }
        var hints = storedSpills(of: workbook)
        var engine = CalculationEngine(workbook: workbook, hints: hints)
        for _ in 0..<4 {
            engine.evaluateAllFormulas()
            let actual = engine.actualSpills()
            if actual == hints { break }
            hints = actual
            engine = CalculationEngine(workbook: workbook, hints: hints)
        }
        engine.evaluateAllFormulas()
        var result = engine.apply(to: workbook)
        workbook.calculationMemo.memo.keep(engine.memoState(of: result))
        // A cycle under iterative calculation runs again from the results
        // just found, until they stop moving or the passes run out.
        guard engine.metCycle, let iteration = workbook.settings.iteration else { return result }
        for _ in 1..<iteration.maximumCount {
            let next = CalculationEngine(workbook: result, hints: hints)
            next.evaluateAllFormulas()
            let previous = result
            result = next.apply(to: result)
            if largestChange(from: previous, to: result) <= iteration.maximumChange { break }
        }
        return result
    }

    // MARK: - Recalculating what an edit reaches

    private static let dynamicFunctions: Set<String> = [
        "NOW", "TODAY", "RAND", "RANDBETWEEN", "RANDARRAY", "OFFSET", "INDIRECT", "INFO", "CELL",
        "SUBTOTAL", "AGGREGATE", "SHEET", "SHEETS", "GETPIVOTDATA",
    ]

    /// The workbook with only the formulas an edit since the last pass reaches
    /// worked out again, or nil when that pass left nothing to go by or the
    /// workbook has something only a whole pass settles.
    private static func recalculatedWhereChanged(_ workbook: Workbook) -> Workbook? {
        typealias Place = CalculationMemo.Place
        let memo = workbook.calculationMemo.memo
        guard var state = memo.take(), workbook.settings.iteration == nil,
              state.signature == CalculationMemo.Signature(workbook),
              !workbook.sheets.contains(where: { !$0.dataTables.isEmpty || !$0.spills.isEmpty }) else { return nil }
        var changed: [Place] = []
        var formulas = Set<Place>()
        var rewritten = Set<Place>()
        for (index, sheet) in workbook.sheets.enumerated() {
            let old = state.cells[index]
            var added = 0
            for (address, cell) in sheet.cells {
                let before = old[address]
                if before == nil { added += 1 }
                guard before != cell else { continue }
                guard cell.arrayExtent == nil, !cell.isSpilled else { return nil }
                let place = Place(sheet: index, address: address)
                changed.append(place)
                if cell.formula != nil { formulas.insert(place) }
                if before?.formula != cell.formula { rewritten.insert(place) }
            }
            if sheet.cells.count - added < old.count {
                for (address, before) in old where sheet.cells[address] == nil {
                    let place = Place(sheet: index, address: address)
                    changed.append(place)
                    if before.formula != nil { rewritten.insert(place) }
                }
            }
            guard changed.count <= 20_000 else { return nil }
        }

        let engine = CalculationEngine(workbook: workbook, hints: [:])
        state.unindex(rewritten)
        for place in rewritten {
            guard let formula = workbook.sheets[place.sheet].cells[place.address]?.formula else { continue }
            state.index(place, engine.dependencies(of: formula, at: place))
        }
        guard let dirty = state.reached(from: changed, formulas: formulas) else { return nil }
        engine.dirty = dirty
        for place in dirty {
            engine.activeSheetIndex = place.sheet
            _ = engine.value(at: place.address, sheetIndex: place.sheet)
        }
        guard !engine.metCycle, !engine.results.values.contains(where: \.isArray) else { return nil }
        let result = engine.apply(to: workbook)
        state.cells = result.sheets.map(\.cells)
        memo.keepPartial(state)
        return result
    }

    /// What the next pass needs to go by, or nil when this workbook has
    /// something only a whole pass settles: arrays, data tables or iteration.
    private func memoState(of result: Workbook) -> CalculationMemo.State? {
        guard !iterates, !results.values.contains(where: \.isArray),
              !result.sheets.contains(where: { !$0.dataTables.isEmpty || !$0.spills.isEmpty }) else { return nil }
        var state = CalculationMemo.State(
            signature: CalculationMemo.Signature(result), cells: result.sheets.map(\.cells),
            ranges: Array(repeating: [], count: result.sheets.count))
        for (index, sheet) in result.sheets.enumerated() {
            for (address, cell) in sheet.cells {
                guard let formula = cell.formula else { continue }
                guard cell.arrayExtent == nil, !cell.isSpilled else { return nil }
                let place = CalculationMemo.Place(sheet: index, address: address)
                state.index(place, dependencies(of: formula, at: place))
            }
        }
        return state
    }

    /// The cells a formula reads, or nil when its text alone doesn't say.
    private func dependencies(of formula: String, at place: CalculationMemo.Place) -> CalculationMemo.Dependencies? {
        guard case .success(let node) = parsed(formula) else { return nil }
        var found = CalculationMemo.Dependencies()
        guard collect(node, sheet: place.sheet, address: place.address, bound: [], depth: 0, into: &found) else {
            return nil
        }
        return found
    }

    private func collect(
        _ node: FormulaNode, sheet: Int, address: CellAddress?, bound: Set<String>, depth: Int,
        forSavedResult: Bool = false, into found: inout CalculationMemo.Dependencies
    ) -> Bool {
        func visit(_ child: FormulaNode, _ bound: Set<String>) -> Bool {
            collect(child, sheet: sheet, address: address, bound: bound, depth: depth, forSavedResult: forSavedResult, into: &found)
        }
        func index(_ name: String?) -> Int? {
            name.map { sheetIndicesByName[$0.lowercased()] } ?? sheet
        }
        func add(_ range: CellRange, on target: Int) {
            if range.isSingleCell {
                found.cells.append(CalculationMemo.Place(sheet: target, address: range.start))
            } else {
                found.ranges.append((target, range))
            }
        }
        func named(_ name: String, on scope: Int) -> Bool {
            guard let definition = workbook.definedName(name, visibleFrom: workbook.sheets[scope].id) else { return true }
            if forSavedResult { found.definitions.append(definition.formula) }
            guard case .success(let inner) = parsed(definition.formula) else { return true }
            guard depth < 6 else { return false }
            return collect(
                inner, sheet: definition.scope.flatMap { workbook.index(of: $0) } ?? scope,
                address: forSavedResult ? address : nil,
                bound: [], depth: depth + 1, forSavedResult: forSavedResult, into: &found)
        }
        switch node {
        case .number, .text, .boolean, .errorLiteral, .missing:
            return true
        case .reference(let name, let cell):
            if let target = index(name) { add(CellRange(cell), on: target) }
            return true
        case .range(let name, let start, let end):
            if let target = index(name) { add(CellRange(start: start, end: end), on: target) }
            return true
        case .sheetSpan(let first, let last, let start, let end):
            guard forSavedResult, let a = index(first), let b = index(last) else { return false }
            for target in min(a, b)...max(a, b) { add(CellRange(start: start, end: end), on: target) }
            return true
        case .spill(let child):
            guard forSavedResult, let address, let ref = resolvedReference(node, sheetIndex: sheet, at: address),
                  let target = index(ref.sheet) else { return false }
            add(ref.range, on: target)
            return visit(child, bound)
        case .structured(let table, let specifier):
            guard let address else { return false }
            let previous = activeSheetIndex
            activeSheetIndex = sheet
            defer { activeSheetIndex = previous }
            if let reference = structuredReference(table: table, specifier: specifier, at: address),
               let target = index(reference.sheet) {
                add(reference.range, on: target)
            }
            return true
        case .definedName(let name, let variable):
            if name == nil, bound.contains(variable.lowercased()) { return true }
            guard let scope = index(name) else { return true }
            if workbook.definedName(variable, visibleFrom: workbook.sheets[scope].id) != nil {
                return named(variable, on: scope)
            }
            guard name == nil else { return true }
            let previous = activeSheetIndex
            activeSheetIndex = sheet
            defer { activeSheetIndex = previous }
            if let reference = structuredReference(table: variable, specifier: "", at: address) {
                if let target = index(reference.sheet) { add(reference.range, on: target) }
                return true
            }
            return !Self.dynamicFunctions.contains(variable.uppercased())
        case .call(let name, let arguments):
            let upper = name.uppercased()
            let lowered = name.lowercased()
            if Self.dynamicFunctions.contains(upper) {
                guard forSavedResult else { return false }
                if upper == "INDIRECT" || upper == "OFFSET", let address,
                   let ref = resolvedReference(node, sheetIndex: sheet, at: address), let target = index(ref.sheet) {
                    add(ref.range, on: target)
                }
            }
            if !FormulaFunctions.isKnown(name), !bound.contains(lowered) {
                if workbook.definedName(name, visibleFrom: workbook.sheets[sheet].id) != nil {
                    guard named(name, on: sheet) else { return false }
                } else if !forSavedResult { return false }
            }
            var inner = bound
            if upper == "LET" {
                // A variable is bound only after its own value: that may read a name it shadows.
                var pending: String?
                for (index, argument) in arguments.enumerated() {
                    if index % 2 == 0, index < arguments.count - 1, case .definedName(nil, let variable) = argument {
                        pending = variable.lowercased()
                        continue
                    }
                    guard visit(argument, inner) else { return false }
                    if let variable = pending { inner.insert(variable) }
                    pending = nil
                }
                return true
            } else if upper == "LAMBDA" {
                for argument in arguments.dropLast() {
                    if case .definedName(nil, let variable) = argument { inner.insert(variable.lowercased()) }
                }
            }
            return arguments.allSatisfy { visit($0, inner) }
        case .invoke(let target, let arguments):
            return visit(target, bound) && arguments.allSatisfy { visit($0, bound) }
        case .unary(_, let operand), .postfixPercent(let operand), .intersect(let operand):
            return visit(operand, bound)
        case .binary(let symbol, let lhs, let rhs):
            if symbol == ":" {
                guard forSavedResult, let address else { return false }
                if let ref = resolvedReference(node, sheetIndex: sheet, at: address), let target = index(ref.sheet) {
                    add(ref.range, on: target)
                }
            }
            return visit(lhs, bound) && visit(rhs, bound)
        case .array(let rows):
            return rows.allSatisfy { $0.allSatisfy { visit($0, bound) } }
        case .union(let parts):
            return parts.allSatisfy { visit($0, bound) }
        }
    }

    /// How far the furthest formula result moved between two passes, with
    /// anything other than one number becoming another counting as no limit.
    private static func largestChange(from old: Workbook, to new: Workbook) -> Double {
        var largest = 0.0
        for (index, sheet) in new.sheets.enumerated() where old.sheets.indices.contains(index) {
            let before = old.sheets[index].cells
            for (address, cell) in sheet.cells where cell.formula != nil {
                let earlier = before[address]?.value ?? .empty
                switch (earlier, cell.value) {
                case (.number(let a), .number(let b)): largest = max(largest, abs(a - b))
                case (.empty, .number(let b)): largest = max(largest, abs(b))
                default: if earlier != cell.value { return .infinity }
                }
            }
        }
        return largest
    }

    /// Evaluates a formula body in the context of a sheet without storing anything.
    public static func preview(formula body: String, in workbook: Workbook, sheetIndex: Int) -> CellValue {
        withLargeStack {
            let engine = CalculationEngine(workbook: workbook)
            engine.activeSheetIndex = sheetIndex
            return engine.evaluate(body: body, sheetIndex: sheetIndex, at: nil).single
        }
    }

    /// Evaluates a formula body as though it stood in the cell at `address`,
    /// without storing anything.
    public static func preview(
        formula body: String, in workbook: Workbook, sheetIndex: Int, at address: CellAddress
    ) -> CellValue {
        withLargeStack {
            let engine = CalculationEngine(workbook: workbook)
            engine.activeSheetIndex = sheetIndex
            return engine.evaluate(body: body, sheetIndex: sheetIndex, at: address).single
        }
    }

    /// The cells a formula names, row by row and no further than their sheet
    /// runs, so that each can be shown in its own format. A formula that
    /// names none gives what it comes to, as plain cells.
    public static func cells(
        namedBy body: String, in workbook: Workbook, sheetIndex: Int, at address: CellAddress
    ) -> [Cell] {
        withLargeStack {
            let engine = CalculationEngine(workbook: workbook)
            engine.activeSheetIndex = sheetIndex
            guard case .success(let node) = engine.parsed(body) else { return [] }
            let evaluator = FormulaEvaluator(context: engine, currentAddress: address)
            if let reference = evaluator.reference(node), let index = engine.resolveSheetIndex(reference.sheet) {
                let sheet = workbook.sheets[index]
                let box = reference.range.normalized
                guard box.start.row < sheet.rowCount, box.start.column < sheet.columnCount else { return [] }
                var cells: [Cell] = []
                CellRange(start: box.start, end: CellAddress(
                    row: min(box.end.row, sheet.rowCount - 1), column: min(box.end.column, sheet.columnCount - 1)
                )).forEachAddress { cells.append(sheet[$0]) }
                return cells
            }
            return evaluator.evaluate(node).rows.flatMap { $0 }.map { Cell(value: $0, formula: nil, style: .default) }
        }
    }

    /// Evaluation recurses once per cell in a chain of references and several
    /// times per LAMBDA call, so it runs on a thread whose stack is sized for
    /// that rather than on whichever thread asked: a secondary thread's half
    /// megabyte runs out a few hundred levels deep.
    private static func withLargeStack<Result: Sendable>(_ body: @escaping @Sendable () -> Result) -> Result {
        #if !canImport(Darwin)
        // WebAssembly has no threads here: the module's own stack, sized when it
        // is linked, is the one evaluation runs on.
        return body()
        #else
        let outcome = LargeStackOutcome<Result>()
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            outcome.value = body()
            finished.signal()
        }
        thread.stackSize = 256 << 20
        thread.qualityOfService = QualityOfService.userInitiated
        thread.start()
        finished.wait()
        return outcome.value!
        #endif
    }

    private func evaluateAllFormulas() {
        for (sheetIndex, sheet) in workbook.sheets.enumerated() {
            activeSheetIndex = sheetIndex
            for (address, cell) in sheet.cells where cell.formula != nil {
                _ = value(at: address, sheetIndex: sheetIndex)
            }
        }
    }

    // MARK: - Writing results back

    private func apply(to workbook: Workbook) -> Workbook {
        var result = workbook
        if usedSavedResult { result.unsupportedFeatures.record(.unreadFormulas, isPreserved: true) }
        let layouts = actualSpills()
        let pending = dirty.map { Dictionary(grouping: $0, by: \.sheet) }
        for (sheetIndex, sheet) in workbook.sheets.enumerated() {
            func refresh(_ address: CellAddress, _ cell: Cell) {
                let value = value(at: address, sheetIndex: sheetIndex)
                let fingerprint = inputFingerprints[.cell(sheet: sheetIndex, address: address)]
                let fingerprintChanged = fingerprint.map { $0 != cell.savedResultInputs } ?? false
                // Most of a recalculation lands on the value already there.
                // Writing it back anyway would copy the sheet's whole cell
                // dictionary for nothing and tell the view every cell moved.
                guard value != cell.value || fingerprintChanged else { return }
                var updated = cell
                updated.value = value
                if let fingerprint { updated.savedResultInputs = fingerprint }
                result.sheets[sheetIndex].cells[address] = updated
            }
            if let pending {
                for place in pending[sheetIndex] ?? [] {
                    if let cell = sheet.cells[place.address], cell.formula != nil { refresh(place.address, cell) }
                }
            } else {
                for (address, cell) in sheet.cells where cell.formula != nil { refresh(address, cell) }
            }

            let spills = layouts[sheetIndex] ?? [:]
            var covered: [CellAddress: CellValue] = [:]
            for (anchor, range) in spills {
                range.forEachAddress { address in
                    guard address != anchor else { return }
                    covered[address] = spilledValue(sheetIndex: sheetIndex, owner: anchor, at: address)
                }
            }
            for (address, cell) in sheet.cells where dirty == nil && cell.isSpilled && covered[address] == nil {
                var cleared = cell
                cleared.value = .empty
                cleared.isSpilled = false
                result.sheets[sheetIndex][address] = cleared
            }
            for (address, value) in covered {
                var cell = sheet[address]
                guard cell.formula == nil, !(cell.isSpilled && cell.value == value) else { continue }
                cell.value = value
                cell.isSpilled = true
                result.sheets[sheetIndex][address] = cell
                // The grid grows to hold a spill, as Excel's would already be big enough.
                if address.row >= result.sheets[sheetIndex].rowCount {
                    result.sheets[sheetIndex].rowCount = min(Worksheet.maximumRowCount, address.row + 1)
                }
                if address.column >= result.sheets[sheetIndex].columnCount {
                    result.sheets[sheetIndex].columnCount = min(Worksheet.maximumColumnCount, address.column + 1)
                }
            }
            if result.sheets[sheetIndex].spills != spills { result.sheets[sheetIndex].spills = spills }

            let styles = conditionalStyles(of: result.sheets[sheetIndex], sheetIndex: sheetIndex)
            if result.sheets[sheetIndex].conditionalStyles != styles {
                result.sheets[sheetIndex].conditionalStyles = styles
            }
        }
        return result
    }

    // MARK: - Conditional formats

    /// What the sheet's rules settle on for each cell they reach.
    ///
    /// Blank cells are tested too, since a rule can style them. A range runs
    /// no further than the sheet: Excel writes a whole column out to its last
    /// row, far past anything here that could be drawn.
    private func conditionalStyles(of sheet: Worksheet, sheetIndex: Int) -> [CellAddress: ConditionalStyle] {
        guard !sheet.conditionalRules.isEmpty else { return [:] }
        var styles: [CellAddress: ConditionalStyle] = [:]
        var stopped = Set<CellAddress>()
        /// Every cell of a range, or only those holding something when it is
        /// too large to walk, as a whole column of a tall sheet is.
        func each(in range: CellRange, _ body: (CellAddress) -> Void) {
            guard Int64(range.rowRange.count) * Int64(range.columnRange.count) > 250_000 else {
                return range.forEachAddress(body)
            }
            for address in sheet.cells.keys.filter(range.contains).sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) {
                body(address)
            }
        }
        for rule in sheet.conditionalRules {
            guard let base = rule.base else { continue }
            if rule.kind != .test {
                // Measured against the whole of the rule's ranges at once.
                var cells: [(address: CellAddress, value: CellValue)] = []
                var seen = Set<CellAddress>()
                for range in rule.ranges {
                    let box = range.normalized
                    guard box.start.row < sheet.rowCount, box.start.column < sheet.columnCount else { continue }
                    each(in: CellRange(start: box.start, end: CellAddress(
                        row: min(box.end.row, sheet.rowCount - 1), column: min(box.end.column, sheet.columnCount - 1)
                    ))) { address in
                        if seen.insert(address).inserted { cells.append((address, sheet[address].value)) }
                    }
                }
                let passed = rule.rangedStyles(cells: cells) { formula in
                    let body = formula.hasPrefix("=") ? String(formula.dropFirst()) : formula
                    guard case .number(let number) = evaluate(body: body, sheetIndex: sheetIndex, at: base).single
                    else { return nil }
                    return number
                }
                for (address, style) in passed where !stopped.contains(address) {
                    styles[address, default: ConditionalStyle()].adopt(style)
                    if rule.stopsIfTrue { stopped.insert(address) }
                }
                continue
            }
            let fill = conditionalFill(of: rule, from: base)
            for range in rule.ranges {
                let box = range.normalized
                guard box.start.row < sheet.rowCount, box.start.column < sheet.columnCount else { continue }
                let shown = CellRange(start: box.start, end: CellAddress(
                    row: min(box.end.row, sheet.rowCount - 1),
                    column: min(box.end.column, sheet.columnCount - 1)
                ))
                each(in: shown) { address in
                    guard !stopped.contains(address) else { return }
                    let result: FormulaValue
                    if let node = fill?.node(
                        rowDelta: address.row - base.row, columnDelta: address.column - base.column
                    ) {
                        result = evaluate(node: node, sheetIndex: sheetIndex, at: address)
                    } else if let test = rule.testFormula(at: address) {
                        result = evaluate(body: test, sheetIndex: sheetIndex, at: address)
                    } else {
                        return
                    }
                    guard Self.passes(result) else { return }
                    styles[address, default: ConditionalStyle()].adopt(rule.style)
                    if rule.stopsIfTrue { stopped.insert(address) }
                }
            }
        }
        return styles
    }

    /// A rule's test parsed once for all its cells, or nil when it can only
    /// be had cell by cell.
    private func conditionalFill(of rule: ConditionalRule, from base: CellAddress) -> FormulaFill? {
        let next = CellAddress(row: base.row + 1, column: base.column + 1)
        guard let origin = rule.testFormula(at: base), let probe = rule.testFormula(at: next),
              case .success(let originNode) = parsed(origin),
              case .success(let probeNode) = parsed(probe) else { return nil }
        return FormulaFill(origin: originNode, probe: probeNode)
    }

    /// Whether a rule's result counts as true. Text and errors do not.
    private static func passes(_ result: FormulaValue) -> Bool {
        switch result.single {
        case .boolean(let flag): return flag
        case .number(let number): return number != 0
        default: return false
        }
    }

    // MARK: - Spilling

    /// Where every formula evaluated so far spills, by sheet.
    private func actualSpills() -> SpillMap {
        var map: SpillMap = [:]
        for key in results.keys {
            guard case .cell(let sheet, let address) = key,
                  let range = spillRange(sheetIndex: sheet, anchor: address) else { continue }
            map[sheet, default: [:]][address] = range
        }
        return map
    }

    /// The block a formula's result occupies, or nil when it is a single value
    /// or has no room to spill.
    private func spillRange(sheetIndex: Int, anchor: CellAddress) -> CellRange? {
        guard let cell = workbook.sheets[sheetIndex].cells[anchor], cell.formula != nil,
              let result = results[.cell(sheet: sheetIndex, address: anchor)] else { return nil }
        if let extent = cell.arrayExtent {
            return CellRange(start: anchor, end: CellAddress(row: anchor.row + extent.rows - 1,
                                                             column: anchor.column + extent.columns - 1))
        }
        guard result.isArray else { return nil }
        let range = CellRange(start: anchor, end: CellAddress(row: anchor.row + result.rowCount - 1,
                                                              column: anchor.column + result.columnCount - 1))
        return isBlocked(sheetIndex: sheetIndex, anchor: anchor, range: range) ? nil : range
    }

    /// Whether anything stands in a spill's way: a formula, a value someone
    /// typed, a merged region, an earlier formula's spill, or the sheet's edge.
    private func isBlocked(sheetIndex: Int, anchor: CellAddress, range: CellRange) -> Bool {
        let key = Key.cell(sheet: sheetIndex, address: anchor)
        if let known = blockedSpills[key] { return known }
        let sheet = workbook.sheets[sheetIndex]
        var blocked = range.end.row >= Worksheet.maximumRowCount || range.end.column >= Worksheet.maximumColumnCount
        if !blocked {
            blocked = sheet.storedAddresses(in: range).contains { address in
                guard address != anchor, let cell = sheet.cells[address] else { return false }
                return cell.formula != nil || (!cell.isSpilled && !cell.value.isEmpty)
            }
        }
        if !blocked {
            blocked = sheet.mergedRanges.contains { merge in
                let box = merge.normalized
                return box.start.row <= range.end.row && box.end.row >= range.start.row
                    && box.start.column <= range.end.column && box.end.column >= range.start.column
            }
        }
        if !blocked, let owned = owners[sheetIndex], !owned.isEmpty {
            func takenByEarlier(_ address: CellAddress) -> Bool {
                guard let owner = owned[address] else { return false }
                return owner != anchor && owner < anchor
            }
            if range.cellCount <= owned.count {
                var found = false
                range.forEachAddress { if !found, takenByEarlier($0) { found = true } }
                blocked = found
            } else {
                blocked = owned.keys.contains { range.contains($0) && takenByEarlier($0) }
            }
        }
        blockedSpills[key] = blocked
        return blocked
    }

    /// The value a spilled-into cell shows, read from the formula spilling there.
    private func spilledValue(sheetIndex: Int, owner: CellAddress, at address: CellAddress) -> CellValue {
        guard let cell = workbook.sheets[sheetIndex].cells[owner], cell.formula != nil else { return .empty }
        let result = formulaResult(sheetIndex: sheetIndex, address: owner, formula: cell.formula ?? "")
        let row = address.row - owner.row
        let column = address.column - owner.column
        guard row >= 0, column >= 0 else { return .empty }
        if let extent = cell.arrayExtent {
            guard row < extent.rows, column < extent.columns else { return .empty }
            return Self.fitted(result, row: row, column: column)
        }
        guard let range = spillRange(sheetIndex: sheetIndex, anchor: owner), range.contains(address) else {
            return .empty
        }
        return result.rows[row][column]
    }

    /// A legacy array formula's value at a position in its fixed block: a
    /// single row or column repeats, and anything past the result is `#N/A`.
    private static func fitted(_ result: FormulaValue, row: Int, column: Int) -> CellValue {
        if case .lambda = result { return .error(.calc) }
        let rows = result.rows
        let r = rows.count == 1 ? 0 : row
        let c = (rows.first?.count ?? 0) == 1 ? 0 : column
        guard r < rows.count, c < rows[r].count else { return .error(.notAvailable) }
        return rows[r][c]
    }

    // MARK: - FormulaContext

    public var currentSheetName: String {
        workbook.sheets.indices.contains(activeSheetIndex) ? workbook.sheets[activeSheetIndex].name : ""
    }

    public func value(at address: CellAddress, sheetName: String?) -> CellValue {
        if let name = sheetName, name.hasPrefix("["), let value = externalValues[name.lowercased()]?[address] {
            return value
        }
        guard let index = resolveSheetIndex(sheetName) else { return .error(.referenceError) }
        return value(at: address, sheetIndex: index)
    }

    public func bounds(forSheetNamed name: String?) -> (rows: Int, columns: Int)? {
        if let name, name.hasPrefix("["), externalValues[name.lowercased()] != nil {
            return (Worksheet.maximumRowCount, Worksheet.maximumColumnCount)
        }
        guard let index = resolveSheetIndex(name) else { return nil }
        let sheet = workbook.sheets[index]
        var rows = sheet.rowCount
        var columns = sheet.columnCount
        // A spill can run past the grid until the grid grows to hold it.
        for range in (hints[index] ?? [:]).values {
            rows = max(rows, range.end.row + 1)
            columns = max(columns, range.end.column + 1)
        }
        return (rows, columns)
    }

    public func tableEdges(forSheetNamed name: String?) -> TableEdges? {
        resolveSheetIndex(name).flatMap { workbook.sheets[$0].tableEdges }
    }

    public func spillRange(anchoredAt address: CellAddress, sheetName: String?) -> CellRange? {
        guard let index = resolveSheetIndex(sheetName),
              workbook.sheets[index].cells[address]?.formula != nil else { return nil }
        _ = value(at: address, sheetIndex: index)
        return spillRange(sheetIndex: index, anchor: address)
    }

    public func resolveDefinedName(_ name: String, sheetName: String?) -> FormulaValue? {
        guard let scopeIndex = resolveSheetIndex(sheetName) else { return nil }
        let scopeID = workbook.sheets[scopeIndex].id
        guard let definition = workbook.definedName(name, visibleFrom: scopeID) else { return nil }

        // A definition is a formula in its own right and may name others, so it
        // gets the same guard cells do rather than a second mechanism.
        let key = Key.definedName(name.lowercased(), scope: definition.scope)
        guard !evaluating.contains(key) else { return .failure(.circularReference) }
        evaluating.insert(key)
        defer { evaluating.remove(key) }

        // Unqualified references inside a sheet-scoped definition belong to the
        // sheet it is scoped to; a workbook-scoped one reads from wherever it
        // was used.
        let previousSheet = activeSheetIndex
        activeSheetIndex = definition.scope.flatMap { workbook.index(of: $0) } ?? scopeIndex
        defer { activeSheetIndex = previousSheet }

        switch parsed(definition.formula) {
        case .failure:
            return .failure(.nameError)
        case .success(let node):
            return FormulaEvaluator(context: self).evaluate(node)
        }
    }

    public func definedNameReference(_ name: String, sheetName: String?) -> FormulaReference? {
        guard let scopeIndex = resolveSheetIndex(sheetName) else { return nil }
        let scopeID = workbook.sheets[scopeIndex].id
        guard let definition = workbook.definedName(name, visibleFrom: scopeID),
              case .success(let node) = parsed(definition.formula) else { return nil }
        let key = Key.definedName(name.lowercased(), scope: definition.scope)
        guard !evaluating.contains(key) else { return nil }
        evaluating.insert(key)
        defer { evaluating.remove(key) }

        let previousSheet = activeSheetIndex
        activeSheetIndex = definition.scope.flatMap { workbook.index(of: $0) } ?? scopeIndex
        defer { activeSheetIndex = previousSheet }
        guard var reference = FormulaEvaluator(context: self).reference(node) else { return nil }
        // Pin the sheet, so the reference still means the same cells once it
        // is read from wherever the name was used.
        if reference.sheet == nil { reference.sheet = workbook.sheets[activeSheetIndex].name }
        return reference
    }

    public func cell(at address: CellAddress, sheetName: String?) -> Cell? {
        guard let index = resolveSheetIndex(sheetName) else { return nil }
        return workbook.sheets[index][address]
    }

    public func isRowHidden(_ row: Int, sheetName: String?) -> Bool {
        guard let index = resolveSheetIndex(sheetName) else { return false }
        return workbook.sheets[index].hiddenRows.contains(row)
    }

    public func isRowFiltered(_ row: Int, sheetName: String?) -> Bool {
        guard let index = resolveSheetIndex(sheetName) else { return false }
        let sheet = workbook.sheets[index]
        return sheet.hiddenRows.contains(row) && sheet.isFilteredRow(row)
    }

    public func sheetNumber(named name: String?) -> Int? {
        resolveSheetIndex(name).map { $0 + 1 }
    }

    public var sheetCount: Int { workbook.sheets.count }

    public func structuredReference(table name: String?, specifier: String, at address: CellAddress?) -> FormulaReference? {
        let table: TableDefinition?
        if let name {
            table = workbook.tables.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        } else {
            let sheetID = workbook.sheets.indices.contains(activeSheetIndex) ? workbook.sheets[activeSheetIndex].id : nil
            table = workbook.tables.first { table in
                table.sheetID == sheetID && address.map { table.range.contains($0) } == true
            }
        }
        guard let table, let sheetIndex = workbook.index(of: table.sheetID),
              let range = table.resolve(specifier, row: address?.row) else { return nil }
        return FormulaReference(sheet: workbook.sheets[sheetIndex].name, range: range)
    }

    public func columnWidth(_ column: Int, sheetName: String?) -> Double? {
        guard let index = resolveSheetIndex(sheetName) else { return nil }
        return Worksheet.columnWidthCharacters(points: workbook.sheets[index].width(ofColumn: column))
    }

    public func sheetNames(from first: String, to last: String) -> [String]? {
        guard let start = sheetIndicesByName[first.lowercased()],
              let end = sheetIndicesByName[last.lowercased()] else { return nil }
        return workbook.sheets[min(start, end)...max(start, end)].map(\.name)
    }

    // MARK: - Evaluation

    private func needsSavedPivotResult(_ node: FormulaNode, sheetIndex: Int) -> Bool {
        func unsupported(_ pivot: PivotTable) -> Bool {
            !pivot.hasResultAxes || workbook.pivotCache(pivot.cacheID)?.source.isExternalModel != false
        }
        let reference: FormulaReference
        switch node {
        case .reference(let name, let address):
            reference = FormulaReference(sheet: name, range: CellRange(address))
        case .range(let name, let start, let end):
            reference = FormulaReference(sheet: name, range: CellRange(start: start, end: end))
        default:
            return workbook.pivotTables.isEmpty || workbook.pivotTables.contains(where: unsupported)
        }
        let index = reference.sheet.flatMap { sheetIndicesByName[$0.lowercased()] } ?? sheetIndex
        guard let pivot = pivot(at: reference, sheetIndex: index) else {
            return workbook.sheets[index].origins != nil || workbook.unsupportedFeatures.preserved.contains(.dataModel)
        }
        return unsupported(pivot)
    }

    private func pivot(at reference: FormulaReference, sheetIndex: Int) -> PivotTable? {
        workbook.pivotTables.last {
            $0.sheetID == workbook.sheets[sheetIndex].id && $0.location.intersects(reference.range)
        }
    }

    func pivotValue(at reference: FormulaReference, name: String, criteria: [(String, CellValue)]) -> CellValue {
        guard let index = resolveSheetIndex(reference.sheet),
              let pivot = pivot(at: reference, sheetIndex: index), let cache = workbook.pivotCache(pivot.cacheID),
              let cell = pivot.resultAddress(name: name, criteria: criteria, cache: cache) else { return .error(.referenceError) }
        let result = value(at: cell, sheetIndex: index)
        return result.isEmpty ? .number(0) : result
    }

    private func resolveSheetIndex(_ name: String?) -> Int? {
        guard let name else { return workbook.sheets.indices.contains(activeSheetIndex) ? activeSheetIndex : nil }
        return sheetIndicesByName[name.lowercased()]
    }

    private func value(at address: CellAddress, sheetIndex: Int) -> CellValue {
        guard workbook.sheets.indices.contains(sheetIndex) else { return .error(.referenceError) }
        let sheet = workbook.sheets[sheetIndex]
        let cell = sheet.cells[address]

        if let cell, let formula = cell.formula {
            let result = formulaResult(sheetIndex: sheetIndex, address: address, formula: formula)
            if cell.arrayExtent != nil { return Self.fitted(result, row: 0, column: 0) }
            if case .lambda = result { return .error(.calc) }
            guard result.isArray else { return result.single }
            return spillRange(sheetIndex: sheetIndex, anchor: address) == nil ? .error(.spill) : result.rows[0][0]
        }
        // A cell another formula spills into, unless someone typed over it.
        if let owner = owners[sheetIndex]?[address], cell == nil || cell?.isSpilled == true || cell?.isBlank == true {
            return spilledValue(sheetIndex: sheetIndex, owner: owner, at: address)
        }
        guard let cell, sheet.contains(address), !cell.isSpilled else { return .empty }
        return cell.value
    }

    /// A formula cell's whole result, computed once.
    private func formulaResult(sheetIndex: Int, address: CellAddress, formula: String) -> FormulaValue {
        let key = Key.cell(sheet: sheetIndex, address: address)
        if let cached = results[key] { return cached }
        if let dirty, !dirty.contains(CalculationMemo.Place(sheet: sheetIndex, address: address)) {
            return .scalar(workbook.sheets[sheetIndex].cells[address]?.value ?? .empty)
        }
        guard !evaluating.contains(key) else {
            metCycle = true
            // Iterating, a formula met again inside its own cycle answers with
            // its result from the pass before.
            if iterates { return .scalar(workbook.sheets[sheetIndex].cells[address]?.value ?? .empty) }
            return .failure(.circularReference)
        }
        evaluating.insert(key)
        defer { evaluating.remove(key) }

        if let saved = savedResult(sheetIndex: sheetIndex, address: address, formula: formula) {
            usedSavedResult = true
            results[key] = saved
            return saved
        }
        if let kept = keptApproximation(sheetIndex: sheetIndex, address: address, formula: formula) {
            results[key] = kept
            return kept
        }
        let previousSheet = activeSheetIndex
        activeSheetIndex = sheetIndex
        let result = evaluate(body: formula, sheetIndex: sheetIndex, at: address)
        activeSheetIndex = previousSheet

        results[key] = result
        return result
    }

    /// For a formula Tables cannot calculate — one calling a web or cube
    /// function, an add-in or something newer than this version, or one it
    /// cannot read at all — the result
    /// the file was saved with, spill and all. Without one there is nothing
    /// better than `#NAME?`, which is what evaluating it gives.
    private func savedResult(sheetIndex: Int, address: CellAddress, formula: String) -> FormulaValue? {
        let sheet = workbook.sheets[sheetIndex]
        guard let cell = sheet.cells[address] else { return nil }
        let hasValue = !cell.value.isEmpty && cell.value != .error(.nameError)
        let node: FormulaNode
        switch parsed(formula) {
        case .success(let parsedNode):
            guard callsUnknownFunction(formula, parsedNode, sheetIndex: sheetIndex) else { return nil }
            node = parsedNode
        case .failure:
            let text = "=" + formula
            let characters = text.contains("]") ? Array(text) : []
            node = .union(FormulaReferenceScanner.references(in: text).compactMap { reference in
                if !characters.isEmpty && characters[reference.range.lowerBound - 1] == "]" { return nil }
                return .range(sheet: reference.sheetName, start: reference.cells.start, end: reference.cells.end)
            })
        }
        // Native Numbers formulas may rely on the last stock price or exchange rate Numbers fetched.
        if sheet.origins == nil {
            let key = Key.cell(sheet: sheetIndex, address: address)
            guard hasValue, cell.savedResultInputs != Cell.invalidatedInputs else {
                inputFingerprints[key] = .some(Cell.invalidatedInputs)
                return nil
            }
            var hasher = Hasher()
            hasher.combine(formula)
            if hashInputs(node, sheetIndex: sheetIndex, address: address, into: &hasher) {
                let signature = hasher.finalize()
                if let recorded = cell.savedResultInputs, recorded != Cell.unverifiedInputs, recorded != signature {
                    inputFingerprints[key] = .some(Cell.invalidatedInputs)
                    return nil
                }
                inputFingerprints[key] = .some(signature)
            }
        }
        guard hasValue else { return nil }
        let block: CellRange?
        if let extent = cell.arrayExtent {
            block = CellRange(start: address, end: CellAddress(row: address.row + extent.rows - 1,
                                                              column: address.column + extent.columns - 1))
        } else {
            block = hints[sheetIndex]?[address]
        }
        guard let block, !block.isSingleCell else { return .scalar(cell.value) }
        return .block(block.rowRange.map { row in
            block.columnRange.map { column in
                let here = CellAddress(row: row, column: column)
                return here == address ? cell.value : (sheet.cells[here]?.value ?? .empty)
            }
        })
    }

    private func hashInputs(_ node: FormulaNode, sheetIndex: Int, address: CellAddress, into hasher: inout Hasher) -> Bool {
        var inputs = CalculationMemo.Dependencies()
        guard collect(node, sheet: sheetIndex, address: address, bound: [], depth: 0,
                      forSavedResult: true, into: &inputs) else { return false }
        for definition in inputs.definitions { hasher.combine(definition) }
        for input in inputs.cells {
            hasher.combine(value(at: input.address, sheetIndex: input.sheet))
        }
        for (index, range) in inputs.ranges {
            let sheet = workbook.sheets[index]
            hasher.combine(range)
            for position in sheet.storedAddresses(in: range).sorted() {
                let input = value(at: position, sheetIndex: index)
                guard !input.isEmpty else { continue }
                hasher.combine(position)
                hasher.combine(input)
            }
        }
        return true
    }

    /// Fingerprints to store on cells once this pass is written back: the
    /// inputs a kept result stands for, or nil where it was recalculated.
    private var inputFingerprints: [Key: Int?] = [:]

    /// A file's saved result for a formula Tables can only approximate, while
    /// the values it reads are the ones it was saved with.
    private func keptApproximation(sheetIndex: Int, address: CellAddress, formula: String) -> FormulaValue? {
        let key = Key.cell(sheet: sheetIndex, address: address)
        guard let cell = workbook.sheets[sheetIndex].cells[address], let recorded = cell.savedResultInputs,
              recorded != Cell.invalidatedInputs, case .success(let node) = parsed(formula),
              !callsUnknownFunction(formula, node, sheetIndex: sheetIndex) else { return nil }
        let calls = FormulaFunctions.approximatedCalls(in: node)
        guard !calls.isEmpty else {
            inputFingerprints[key] = .some(nil)
            return nil
        }
        let previousSheet = activeSheetIndex
        activeSheetIndex = sheetIndex
        let evaluator = FormulaEvaluator(context: self, currentAddress: address)
        var hasher = Hasher()
        hasher.combine(formula)
        _ = hashInputs(node, sheetIndex: sheetIndex, address: address, into: &hasher)
        for arguments in calls {
            for argument in arguments { hasher.combine(evaluator.evaluate(argument)) }
        }
        activeSheetIndex = previousSheet
        let fingerprint = hasher.finalize()
        guard recorded == Cell.unverifiedInputs || recorded == fingerprint else {
            inputFingerprints[key] = .some(nil)
            return nil
        }
        inputFingerprints[key] = .some(fingerprint)
        let block = hints[sheetIndex]?[address] ?? CellRange(address)
        let sheet = workbook.sheets[sheetIndex]
        return .block(block.rowRange.map { row in
            block.columnRange.map { column in
                let here = CellAddress(row: row, column: column)
                return here == address ? cell.value : (sheet.cells[here]?.value ?? .empty)
            }
        })
    }

    private var unknownCallCache: [Int: [String: Bool]] = [:]

    private func callsUnknownFunction(_ formula: String, _ node: FormulaNode, sheetIndex: Int) -> Bool {
        if let known = unknownCallCache[sheetIndex]?[formula] { return known }
        let names = Set(workbook.definedNames.map { $0.name.lowercased() })
        let found = unknownCalls(in: node, bound: [], definedNames: names, sheetIndex: sheetIndex)
        unknownCallCache[sheetIndex, default: [:]][formula] = found
        return found
    }

    /// Whether anything in `node` calls a name that is neither a built-in
    /// function, a defined name, nor a LET or LAMBDA name in reach.
    private func unknownCalls(in node: FormulaNode, bound: Set<String>, definedNames: Set<String>, sheetIndex: Int) -> Bool {
        func visit(_ child: FormulaNode, _ bound: Set<String>) -> Bool {
            unknownCalls(in: child, bound: bound, definedNames: definedNames, sheetIndex: sheetIndex)
        }
        switch node {
        case .call(let name, let arguments):
            if name == "GETPIVOTDATA", arguments.count >= 2, needsSavedPivotResult(arguments[1], sheetIndex: sheetIndex) {
                return true
            }
            let lowered = name.lowercased()
            if !FormulaFunctions.isKnown(name), !bound.contains(lowered), !definedNames.contains(lowered) {
                return true
            }
            var inner = bound
            if name == "LET" {
                for (index, argument) in arguments.enumerated() where index % 2 == 0 && index < arguments.count - 1 {
                    if case .definedName(nil, let variable) = argument { inner.insert(variable.lowercased()) }
                }
            } else if name == "LAMBDA" {
                for argument in arguments.dropLast() {
                    if case .definedName(nil, let variable) = argument { inner.insert(variable.lowercased()) }
                }
            }
            return arguments.contains { visit($0, inner) }
        case .invoke(let target, let arguments):
            return visit(target, bound) || arguments.contains { visit($0, bound) }
        case .unary(_, let operand), .postfixPercent(let operand), .intersect(let operand), .spill(let operand):
            return visit(operand, bound)
        case .binary(_, let lhs, let rhs):
            return visit(lhs, bound) || visit(rhs, bound)
        case .array(let rows):
            return rows.contains { $0.contains { visit($0, bound) } }
        case .union(let parts):
            return parts.contains { visit($0, bound) }
        default:
            return false
        }
    }

    /// `address` is the cell the formula lives in, which `ROW()` and `COLUMN()`
    /// report when called with no argument.
    private func evaluate(body: String, sheetIndex: Int, at address: CellAddress?) -> FormulaValue {
        switch parsed(body) {
        case .failure:
            return .failure(.nameError)
        case .success(let node):
            return evaluate(node: node, sheetIndex: sheetIndex, at: address)
        }
    }

    private func evaluate(node: FormulaNode, sheetIndex: Int, at address: CellAddress?) -> FormulaValue {
        let previousSheet = activeSheetIndex
        activeSheetIndex = sheetIndex
        defer { activeSheetIndex = previousSheet }
        return FormulaEvaluator(context: self, currentAddress: address).evaluate(node)
    }

    private func parsed(_ body: String) -> Result<FormulaNode, FormulaParseFailure> {
        if let cached = parseCache[body] { return cached }
        let outcome: Result<FormulaNode, FormulaParseFailure>
        do {
            let external = ExternalFormula(body)
            for ref in external?.references ?? [] {
                guard let name = ref.sheetName, let values = externalValues[name.lowercased()],
                      ref.cells.cellCount <= values.count else { throw FormulaParseFailure(message: "Missing linked cells") }
                var complete = true
                ref.cells.forEachAddress { if values[$0] == nil { complete = false } }
                if !complete { throw FormulaParseFailure(message: "Missing linked cells") }
            }
            outcome = .success(try FormulaParser.parse(external?.body ?? body))
        } catch let error as FormulaParseError {
            outcome = .failure(FormulaParseFailure(message: error.message))
        } catch let error as FormulaLexError {
            outcome = .failure(FormulaParseFailure(message: error.message))
        } catch {
            outcome = .failure(FormulaParseFailure(message: "Invalid formula"))
        }
        parseCache[body] = outcome
        return outcome
    }
}

/// Carries a result back from the evaluation thread, which hands it over
/// before signalling and never touches it again.
private final class LargeStackOutcome<Value>: @unchecked Sendable {
    var value: Value?
}

extension Workbook {
    /// Refreshes every cached formula result in place.
    public mutating func recalculate() {
        self = CalculationEngine.recalculated(self)
        // What reads a data table's results is worked out once more with them.
        if sheets.contains(where: { !$0.dataTables.isEmpty }), recalculateDataTables() {
            self = CalculationEngine.recalculated(self)
        }
    }
}

// MARK: - Parsing user input

public enum CellInputParser {
    /// The cell that typing `input` over `existing` leaves: its style kept,
    /// and its text's runs too when the text is what it already was, so
    /// stepping through a cell in the editor does not flatten it.
    public static func cell(from input: String, replacing existing: Cell) -> Cell {
        // Committing what the editor opened with changes nothing, so a kept
        // array block or saved result survives stepping through the cell.
        if input == existing.entryText { return existing }
        var cell = cell(from: input, inheriting: existing.style)
        if existing.formula == nil, cell.formula == nil, case .text(let text) = cell.value,
           let runs = existing.richText?.edited(to: text) {
            cell.richText = runs
        } else if let font = existing.richText?.uniformFont {
            cell.style = font.applied(to: cell.style)
        }
        return cell
    }

    /// Interprets raw text typed into a cell: formulas, numbers, percentages,
    /// booleans, and everything else as text.
    public static func cell(from input: String, inheriting style: CellStyle, conventions: InputConventions = .user) -> Cell {
        var cell = Cell(value: .empty, formula: nil, style: style)
        cell.style.hasQuotePrefix = false
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty { return cell }

        // A leading apostrophe keeps what follows as text, as in Excel.
        if input.hasPrefix("'") {
            let text = String(input.dropFirst())
            guard !text.isEmpty else { return cell }
            cell.value = .text(text)
            cell.style.hasQuotePrefix = true
            return cell
        }

        if trimmed.hasPrefix("=") {
            cell.formula = String(trimmed.dropFirst())
            cell.value = .empty
            return cell
        }

        // Explicitly text-formatted cells never coerce.
        if style.numberFormat == NumberFormatPreset.text.code {
            cell.value = .text(input)
            return cell
        }

        if trimmed.caseInsensitiveCompare("TRUE") == .orderedSame {
            cell.value = .boolean(true)
            return cell
        }
        if trimmed.caseInsensitiveCompare("FALSE") == .orderedSame {
            cell.value = .boolean(false)
            return cell
        }
        if let error = CellError.allCases.first(where: { $0.rawValue == trimmed.uppercased() }) {
            cell.value = .error(error)
            return cell
        }
        if let number = number(from: trimmed, conventions: conventions) {
            cell.value = .number(number.value)
            if let format = number.impliedFormat, cell.style.numberFormat == NumberFormatPreset.general.code {
                cell.style.numberFormat = format
            }
            return cell
        }
        if let dateTime = dateTime(from: trimmed, conventions: conventions) {
            cell.value = .number(dateTime.serial)
            if !CellFormatter.isDateFormat(cell.style.numberFormat) {
                cell.style.numberFormat = dateTime.format.code
            }
            return cell
        }
        cell.value = .text(input)
        return cell
    }

    private static func dateTime(from text: String, conventions: InputConventions) -> (serial: Double, format: NumberFormatPreset)? {
        // Dotted text like `1.2.3` is a version number far more often than a date.
        guard !text.contains(".") || text.contains(":") else { return nil }
        if let time = FormulaValueParser.time(from: text) { return (time, .time) }
        if let date = FormulaValueParser.date(from: text, conventions: conventions) { return (date, .date) }
        if let both = FormulaValueParser.dateTime(from: text, conventions: conventions) { return (both, .dateTime) }
        return nil
    }

    private struct ParsedNumber {
        var value: Double
        var impliedFormat: String?
    }

    private static func number(from text: String, conventions: InputConventions) -> ParsedNumber? {
        var working = Substring(text)
        var impliedFormat: String?
        var sign = ""
        if let first = working.first, first == "-" || first == "+" {
            sign = first == "-" ? "-" : ""
            working = working.dropFirst()
        }
        if working.hasSuffix("%") {
            working = working.dropLast()
            impliedFormat = NumberFormatPreset.percent.code
        } else if let yen = YenNotation.body(of: working) {
            if let counted = YenNotation.counted(yen) {
                return ParsedNumber(value: sign == "-" ? -counted : counted, impliedFormat: yenFormat)
            }
            working = yen
            impliedFormat = yenFormat
        } else if let first = working.first, let format = currencyFormats[first] {
            working = working.dropFirst()
            impliedFormat = format
        }
        let reading = plainDecimal(working, decimalComma: conventions.decimalComma)
            ?? (conventions.acceptsDecimalComma ? plainDecimal(working, decimalComma: true) : nil)
        guard let (digits, grouped) = reading,
              let value = Double(sign + digits), value.isFinite else { return nil }
        if impliedFormat == NumberFormatPreset.percent.code {
            return ParsedNumber(value: value / 100, impliedFormat: impliedFormat)
        }
        if impliedFormat == nil, grouped { impliedFormat = NumberFormatPreset.thousands.code }
        return ParsedNumber(value: value, impliedFormat: impliedFormat)
    }

    private static let yenFormat = "\"¥\"#,##0"

    private static let currencyFormats: [Character: String] = [
        "$": NumberFormatPreset.currency.code,
        "€": "\"€\"#,##0.00",
        "£": "\"£\"#,##0.00",
    ]

    /// Accepts only plain decimal notation, so `inf`, `nan` and `0x10` stay
    /// text, and reads a group separator only between groups of three digits.
    /// Returns the number in `.` notation, and whether it had group separators.
    private static func plainDecimal(_ text: Substring, decimalComma: Bool) -> (String, Bool)? {
        let decimalMark: Character = decimalComma ? "," : "."
        let groupMark: Character = decimalComma ? "." : ","
        var mantissa = text
        var exponent = ""
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = text[..<e]
            let tail = text[text.index(after: e)...]
            let unsigned = tail.first == "+" || tail.first == "-" ? tail.dropFirst() : tail
            guard !unsigned.isEmpty, unsigned.allSatisfy(\.isPlainDigit) else { return nil }
            exponent = "e" + tail
        }
        let parts = mantissa.split(separator: decimalMark, maxSplits: 1, omittingEmptySubsequences: false)
        let whole = parts[0]
        let fraction = parts.count > 1 ? parts[1] : ""
        guard fraction.allSatisfy(\.isPlainDigit), !(whole.isEmpty && fraction.isEmpty) else { return nil }
        var grouped = false
        var wholeDigits = String(whole)
        if whole.contains(groupMark) {
            guard exponent.isEmpty else { return nil }
            let groups = whole.split(separator: groupMark, omittingEmptySubsequences: false)
            guard (1...3).contains(groups[0].count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }),
                  groups.allSatisfy({ $0.allSatisfy(\.isPlainDigit) }) else { return nil }
            grouped = true
            wholeDigits = groups.joined()
        } else {
            guard whole.allSatisfy(\.isPlainDigit) else { return nil }
        }
        if wholeDigits.isEmpty { wholeDigits = "0" }
        return (wholeDigits + (fraction.isEmpty ? "" : "." + fraction) + exponent, grouped)
    }
}

private extension Character {
    var isPlainDigit: Bool { ("0"..."9").contains(self) }
}
