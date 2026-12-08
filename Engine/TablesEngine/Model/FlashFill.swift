import Foundation

extension Worksheet {
    /// What finishes `typed` from the text already in the cell's column: the
    /// rest of the one entry, in the block of filled cells around it, that
    /// starts the same way. Nil when none does or several do.
    public func completionSuffix(for typed: String, at address: CellAddress) -> String? {
        guard let first = typed.first, !"=+-'".contains(first), !typed.contains(where: \.isNewline),
              typed.contains(where: \.isLetter) else { return nil }
        let wanted = typed.lowercased()
        var found: String?
        func take(_ row: Int) -> Bool {
            let cell = self[CellAddress(row: row, column: address.column)]
            guard cell.formula != nil || cell.value != .empty else { return false }
            guard cell.formula == nil, case .text(let text) = cell.value, text.count > typed.count,
                  !text.contains(where: \.isNewline), text.prefix(typed.count).lowercased() == wanted else { return true }
            if let found, found.lowercased() != text.lowercased() { return false }
            found = found ?? text
            return true
        }
        var isAmbiguous = false
        var row = address.row - 1
        while row >= 0, address.row - row <= 2_000 {
            let before = found
            guard take(row) else {
                isAmbiguous = before != nil && self[CellAddress(row: row, column: address.column)].value != .empty
                break
            }
            row -= 1
        }
        row = address.row + 1
        while !isAmbiguous, row < rowCount, row - address.row <= 2_000 {
            let before = found
            guard take(row) else {
                isAmbiguous = before != nil && self[CellAddress(row: row, column: address.column)].value != .empty
                break
            }
            row += 1
        }
        guard !isAmbiguous, let found else { return nil }
        return String(found.dropFirst(typed.count))
    }

    /// Fills the blanks of `column` inside `range` after the pattern its
    /// filled cells show from the other columns of their rows. Returns how
    /// many cells were filled, or nil when no pattern explains the examples.
    public mutating func flashFill(column: Int, in range: CellRange, hasHeader: Bool) -> Int? {
        var box = range.normalized
        if hasHeader, box.start.row < box.end.row { box.start.row += 1 }
        box.end.row = trimmedToContent(box).end.row
        let sourceColumns = box.columnRange.filter { $0 != column }
        guard !sourceColumns.isEmpty else { return nil }
        func sources(_ row: Int) -> [String] {
            sourceColumns.map { CellFormatter.displayText(for: self[CellAddress(row: row, column: $0)]) }
        }
        var examples: [FlashFill.Example] = []
        var blanks: [Int] = []
        for row in box.rowRange {
            let cell = self[CellAddress(row: row, column: column)]
            if cell.formula == nil, cell.value == .empty {
                blanks.append(row)
            } else if examples.count < 12 {
                examples.append(FlashFill.Example(sources: sources(row), output: CellFormatter.displayText(for: cell)))
            }
        }
        guard !examples.isEmpty, !blanks.isEmpty, let program = FlashFill.program(for: examples) else { return nil }
        var filled = 0
        for row in blanks {
            let given = sources(row)
            guard given.contains(where: { !$0.isEmpty }), let text = FlashFill.run(program, on: given), !text.isEmpty else {
                continue
            }
            let address = CellAddress(row: row, column: column)
            self[address] = CellInputParser.cell(from: text, inheriting: self[address].styleWithoutRuns)
            filled += 1
        }
        return filled
    }
}

/// Works out, from examples, how a column is made from the ones beside it:
/// pieces of their text, changed in case or cut to an initial, with fixed
/// text between.
public enum FlashFill {
    public struct Example: Sendable {
        public var sources: [String]
        public var output: String

        public init(sources: [String], output: String) {
            self.sources = sources
            self.output = output
        }
    }

    public enum Transform: Hashable, Sendable, CaseIterable {
        case asIs, capitalized, upper, lower, initial, upperInitial

        func applied(to text: String) -> String {
            switch self {
            case .asIs: return text
            case .capitalized: return text.prefix(1).uppercased() + text.dropFirst().lowercased()
            case .upper: return text.uppercased()
            case .lower: return text.lowercased()
            case .initial: return String(text.prefix(1))
            case .upperInitial: return text.prefix(1).uppercased()
            }
        }
    }

    public enum Piece: Hashable, Sendable {
        case literal(String)
        case whole(column: Int, Transform)
        /// A word or number of a source, counted from its start or its end.
        case token(column: Int, index: Int, fromEnd: Bool, Transform)
        /// Characters of a source that is one unbroken run, by position.
        case slice(column: Int, start: Int, length: Int)
    }

    /// The words and numbers of `text`, split wherever letters, digits and
    /// other characters meet.
    static func tokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var kind = 0
        for character in text {
            let next = character.isNumber ? 1 : (character.isLetter ? 2 : 0)
            if next != kind, !current.isEmpty {
                tokens.append(current)
                current = ""
            }
            kind = next
            if next != 0 { current.append(character) }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    public static func run(_ program: [Piece], on sources: [String]) -> String? {
        var result = ""
        for piece in program {
            switch piece {
            case .literal(let text):
                result += text
            case .whole(let column, let transform):
                guard column < sources.count else { return nil }
                result += transform.applied(to: sources[column])
            case .token(let column, let index, let fromEnd, let transform):
                guard column < sources.count else { return nil }
                let tokens = tokens(sources[column])
                let place = fromEnd ? tokens.count - 1 - index : index
                guard tokens.indices.contains(place) else { return nil }
                result += transform.applied(to: tokens[place])
            case .slice(let column, let start, let length):
                guard column < sources.count else { return nil }
                let characters = Array(sources[column])
                guard start + length <= characters.count else { return nil }
                result += String(characters[start..<(start + length)])
            }
        }
        return result
    }

    /// The simplest program that turns every example's sources into its
    /// output, or nil when the search finds none.
    public static func program(for examples: [Example]) -> [Piece]? {
        guard let lead = examples.max(by: { $0.output.count < $1.output.count }), !lead.output.isEmpty else { return nil }
        let output = Array(lead.output)
        let sourceTokens = lead.sources.map(tokens)
        var budget = 40_000
        var best: [Piece]?

        func fits(_ program: [Piece]) -> Bool {
            examples.allSatisfy { run(program, on: $0.sources) == $0.output }
        }

        func matches(_ text: String, at position: Int) -> Bool {
            let wanted = Array(text)
            guard !wanted.isEmpty, position + wanted.count <= output.count else { return false }
            return Array(output[position..<(position + wanted.count)]) == wanted
        }

        func candidates(at position: Int) -> [(piece: Piece, length: Int)] {
            var found: [(Piece, Int)] = []
            for (column, source) in lead.sources.enumerated() where !source.isEmpty {
                let tokens = sourceTokens[column]
                for transform in [Transform.asIs, .capitalized, .upper, .lower] {
                    let text = transform.applied(to: source)
                    if transform == .asIs || text != source, matches(text, at: position) {
                        found.append((.whole(column: column, transform), text.count))
                    }
                }
                for (index, token) in tokens.enumerated() {
                    for transform in Transform.allCases {
                        let text = transform.applied(to: token)
                        let isInitial = transform == .initial || transform == .upperInitial
                        if isInitial, token.first?.isLetter != true || token.count < 2 { continue }
                        guard transform == .asIs || text != token, matches(text, at: position) else { continue }
                        found.append((.token(column: column, index: index, fromEnd: false, transform), text.count))
                        found.append((.token(column: column, index: tokens.count - 1 - index, fromEnd: true, transform), text.count))
                    }
                }
                if tokens.count == 1, tokens[0] == source, source.count >= 4 {
                    let characters = Array(source)
                    for start in characters.indices {
                        var length = 0
                        while start + length < characters.count, position + length < output.count,
                              characters[start + length] == output[position + length] { length += 1 }
                        if length >= 2, length < characters.count { found.append((.slice(column: column, start: start, length: length), length)) }
                    }
                }
            }
            // Longer pieces first, and among equals the order they were found in.
            return found.enumerated().sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }.map(\.element)
        }

        func search(_ position: Int, _ program: [Piece], literals: Int) {
            guard best == nil, budget > 0 else { return }
            budget -= 1
            if position == output.count {
                if program.contains(where: { if case .literal = $0 { false } else { true } }), fits(program) { best = program }
                return
            }
            for (piece, length) in candidates(at: position) {
                search(position + length, program + [piece], literals: literals)
                if best != nil { return }
            }
            guard literals < 40 else { return }
            var extended = program
            if case .literal(let text)? = extended.last {
                extended[extended.count - 1] = .literal(text + String(output[position]))
            } else {
                extended.append(.literal(String(output[position])))
            }
            search(position + 1, extended, literals: literals + 1)
        }

        search(0, [], literals: 0)
        return best
    }
}
