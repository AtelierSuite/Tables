import Foundation

/// What the last recalculation left behind, for the next to work out only what an edit reaches.
final class CalculationMemo: @unchecked Sendable {
    struct Place: Hashable, Sendable {
        var sheet: Int
        var address: CellAddress
    }

    struct Dependencies: Sendable {
        var definitions: [String] = []
        var cells: [Place] = []
        var ranges: [(sheet: Int, range: CellRange)] = []
    }

    struct RangeEntry: Sendable {
        var top: Int
        var left: Int
        var bottom: Int
        var right: Int
        var owner: Place

        func contains(_ address: CellAddress) -> Bool {
            address.row >= top && address.row <= bottom && address.column >= left && address.column <= right
        }
    }

    struct Signature: Hashable, Sendable {
        var sheets: [Worksheet.ID]
        var names: [String]
        var definedNames: [DefinedName]
        var tables: [TableDefinition]
        var settings: WorkbookSettings
        var sizes: [[Int]]
        var edges: [TableEdges?]
    }

    struct State: Sendable {
        var signature: Signature
        var cells: [[CellAddress: Cell]]
        /// Formulas worked out every time: volatile ones, and any whose reach
        /// can't be read off their text.
        var dynamic: Set<Place> = []
        var forward: [Place: Dependencies] = [:]
        var singles: [Place: [Place]] = [:]
        var ranges: [[RangeEntry]]

        mutating func index(_ owner: Place, _ dependencies: Dependencies?) {
            guard let dependencies else {
                dynamic.insert(owner)
                return
            }
            forward[owner] = dependencies
            for cell in dependencies.cells { singles[cell, default: []].append(owner) }
            for (sheet, range) in dependencies.ranges where ranges.indices.contains(sheet) {
                let box = range.normalized
                ranges[sheet].append(RangeEntry(
                    top: box.start.row, left: box.start.column, bottom: box.end.row, right: box.end.column, owner: owner))
            }
        }

        mutating func unindex(_ owners: Set<Place>) {
            guard !owners.isEmpty else { return }
            var sheets = Set<Int>()
            for owner in owners {
                dynamic.remove(owner)
                guard let dependencies = forward.removeValue(forKey: owner) else { continue }
                for cell in dependencies.cells {
                    singles[cell]?.removeAll { $0 == owner }
                    if singles[cell]?.isEmpty == true { singles[cell] = nil }
                }
                for (sheet, _) in dependencies.ranges { sheets.insert(sheet) }
            }
            for sheet in sheets where ranges.indices.contains(sheet) {
                ranges[sheet].removeAll { owners.contains($0.owner) }
            }
        }

        /// The formulas an edit to `changed` reaches, through any number of
        /// others, along with every formula worked out each time and what
        /// reads those. Nil when following them would cost more than starting over.
        func reached(from changed: [Place], formulas: Set<Place>) -> Set<Place>? {
            var dirty = formulas.union(dynamic)
            var queue = changed + Array(dynamic)
            var live = ranges
            let reach = ranges.map { entries -> RangeEntry? in
                guard var box = entries.first else { return nil }
                for entry in entries.dropFirst() {
                    box.top = min(box.top, entry.top)
                    box.left = min(box.left, entry.left)
                    box.bottom = max(box.bottom, entry.bottom)
                    box.right = max(box.right, entry.right)
                }
                return box
            }
            var budget = 40_000_000
            while let place = queue.popLast() {
                for owner in singles[place] ?? [] where dirty.insert(owner).inserted { queue.append(owner) }
                guard live.indices.contains(place.sheet), reach[place.sheet]?.contains(place.address) == true
                else { continue }
                budget -= live[place.sheet].count
                guard budget > 0 else { return nil }
                var index = 0
                while index < live[place.sheet].count {
                    let entry = live[place.sheet][index]
                    guard entry.contains(place.address) else {
                        index += 1
                        continue
                    }
                    if dirty.insert(entry.owner).inserted { queue.append(entry.owner) }
                    live[place.sheet].swapAt(index, live[place.sheet].count - 1)
                    live[place.sheet].removeLast()
                }
            }
            return dirty
        }
    }

    private let lock = NSLock()
    private var state: State?
    private var partial = 0

    /// How many recalculations have worked out less than everything.
    var partialPasses: Int {
        lock.lock()
        defer { lock.unlock() }
        return partial
    }

    func keepPartial(_ new: State) {
        lock.lock()
        state = new
        partial += 1
        lock.unlock()
    }

    /// Hands the state over, leaving nothing behind, so whoever takes it
    /// can change it without copying it.
    func take() -> State? {
        lock.lock()
        defer { lock.unlock() }
        let taken = state
        state = nil
        return taken
    }

    func keep(_ new: State?) {
        lock.lock()
        state = new
        lock.unlock()
    }
}

struct CalculationMemoBox: Hashable, Sendable {
    let memo = CalculationMemo()

    static func == (lhs: Self, rhs: Self) -> Bool { true }
    func hash(into hasher: inout Hasher) {}
}

extension CalculationMemo.Signature {
    init(_ workbook: Workbook) {
        sheets = workbook.sheets.map(\.id)
        names = workbook.sheets.map(\.name)
        definedNames = workbook.definedNames
        tables = workbook.tables
        settings = workbook.settings
        sizes = workbook.sheets.map { [$0.rowCount, $0.columnCount] }
        edges = workbook.sheets.map(\.tableEdges)
    }
}
