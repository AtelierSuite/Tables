import Foundation

struct QueryRows {
    var columns: [String]
    var rows: [[CellValue]]

    struct Join {
        var name: String
        var kind: String
        var leftKeys: [Int]
        var rightKeys: [Int]
        var columns: [String]
        var rows: [[CellValue]]
    }

    var join: Join?

    func index(_ column: String) throws -> Int {
        guard let i = columns.firstIndex(of: column) else { throw Workbook.QueryError.unsupported }
        return i
    }
}

struct PowerQueryM {
    private typealias Tokens = ArraySlice<String>
    private let source: (String) throws -> QueryRows
    private var definitions: [String: Tokens] = [:]
    private var active: Set<String> = []
    private var cache: [String: QueryRows] = [:]
    private var budget = 10_000_000
    private static let unsupported = Workbook.QueryError.unsupported

    init(_ section: String, source: @escaping (String) throws -> QueryRows) throws {
        self.source = source
        var tokens = try Self.lex(section)[...]
        guard tokens.first == "section", tokens.count >= 3, tokens.dropFirst(2).first == ";" else { throw Self.unsupported }
        tokens = tokens.dropFirst(3)
        while !tokens.isEmpty {
            guard tokens.popFirst() == "shared", let name = tokens.popFirst(), tokens.popFirst() == "=",
                  let end = tokens.firstIndex(of: ";"), definitions[name] == nil else { throw Self.unsupported }
            definitions[name] = tokens[..<end]
            tokens = tokens[(end + 1)...]
        }
    }

    private static func lex(_ text: String) throws -> [String] {
        var chars = text[...]
        var tokens: [String] = []
        let symbols = "(){}[],;=<>+-*/&"
        while let first = chars.popFirst() {
            guard tokens.count < 100_000 else { throw unsupported }
            if first.isWhitespace || first == "\u{feff}" { continue }
            if first == "/", chars.first == "/" {
                chars = chars.drop(while: { !$0.isNewline })
            } else if first == "/", chars.first == "*" {
                chars.removeFirst()
                while !chars.isEmpty && !chars.hasPrefix("*/") { chars.removeFirst() }
                guard !chars.isEmpty else { throw unsupported }
                chars = chars.dropFirst(2)
            } else if first == "\"" || (first == "#" && chars.first == "\"") {
                if first == "#" { chars.removeFirst() }
                var value = first == "#" ? "#" : "\""
                while true {
                    guard let next = chars.popFirst() else { throw unsupported }
                    if next == "\"" {
                        if chars.first != "\"" { break }
                        chars.removeFirst()
                    }
                    if next == "#", chars.first == "(" { throw unsupported }
                    value.append(next)
                }
                tokens.append(value)
            } else if symbols.contains(first) {
                var token = String(first)
                if (first == "<" || first == ">") && chars.first == "=" || first == "<" && chars.first == ">" {
                    token.append(chars.removeFirst())
                }
                tokens.append(token)
            } else {
                guard first.isLetter || first.isNumber || first == "_" else { throw unsupported }
                let tail = chars.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
                tokens.append(String(first) + tail)
                chars = chars.dropFirst(tail.count)
            }
        }
        return tokens
    }

    private static func split(_ tokens: Tokens, separator: String = ",") throws -> [Tokens] {
        var parts: [Tokens] = []
        var stack: [String] = []
        var start = tokens.startIndex
        for i in tokens.indices {
            let token = tokens[i]
            if let end = ["(": ")", "{": "}", "[": "]"][token] { stack.append(end) }
            else if [")", "}", "]"].contains(token) {
                guard stack.popLast() == token else { throw unsupported }
            } else if token == separator && stack.isEmpty {
                guard start < i else { throw unsupported }
                parts.append(tokens[start..<i])
                start = i + 1
            }
        }
        guard stack.isEmpty, start < tokens.endIndex else { throw unsupported }
        parts.append(tokens[start...])
        return parts
    }

    private static func list(_ tokens: Tokens) throws -> [Tokens] {
        guard tokens.first == "{", tokens.last == "}" else { throw unsupported }
        return try split(tokens.dropFirst().dropLast())
    }

    private static func string(_ tokens: Tokens) throws -> String {
        guard tokens.count == 1, let token = tokens.first, token.first == "\"" else { throw unsupported }
        return String(token.dropFirst())
    }

    mutating func evaluate(_ name: String) throws -> QueryRows {
        if let result = cache[name] { return result }
        guard active.count < 32, active.insert(name).inserted else { throw Self.unsupported }
        defer { active.remove(name) }
        guard let expression = definitions[name] ?? definitions["#" + name] else { throw Self.unsupported }
        var steps: [String: QueryRows] = [:]
        let result: QueryRows
        if expression.first == "let" {
            let parts = try Self.split(expression.dropFirst(), separator: "in")
            guard parts.count == 2 else { throw Self.unsupported }
            for step in try Self.split(parts[0]) {
                guard let key = step.first, step.dropFirst().first == "=", steps[key] == nil else { throw Self.unsupported }
                steps[key] = try run(step.dropFirst(2), steps: steps)
            }
            result = try run(parts[1], steps: steps)
        } else {
            result = try run(expression, steps: steps)
        }
        cache[name] = result
        return result
    }

    private mutating func run(_ input: Tokens, steps: [String: QueryRows], depth: Int = 0) throws -> QueryRows {
        guard let function = input.first, depth < 32 else { throw Self.unsupported }
        if input.count == 1 {
            if let prior = steps[function] { return prior }
            return try evaluate(function)
        }
        if input.starts(with: ["Excel.CurrentWorkbook", "(", ")", "{", "[", "Name", "="]),
           input.count == 13, input.suffix(5).elementsEqual(["]", "}", "[", "Content", "]"]) {
            let result = try source(Self.string(input.dropFirst(7).prefix(1)))
            try charge(result)
            return result
        }
        guard input.dropFirst().first == "(", input.last == ")" else { throw Self.unsupported }
        let args = try Self.split(input.dropFirst(2).dropLast())
        if function == "Table.Combine", (1...2).contains(args.count) {
            var tables: [QueryRows] = []
            var columns: [String] = []
            var names: Set<String> = []
            for part in try Self.list(args[0]) {
                let next = try run(part, steps: steps, depth: depth + 1)
                guard next.join == nil else { throw Self.unsupported }
                try charge(next)
                tables.append(next)
                for name in next.columns where names.insert(name).inserted { columns.append(name) }
            }
            if args.count == 2 { columns = try Self.list(args[1]).map(Self.string) }
            guard Set(columns).count == columns.count else { throw Self.unsupported }
            var combined = QueryRows(columns: columns, rows: [])
            for table in tables {
                try charge(rows: table.rows.count, columns: columns.count)
                let indices = Dictionary(uniqueKeysWithValues: zip(table.columns, table.columns.indices))
                let positions = columns.map { indices[$0] }
                for row in table.rows { combined.rows.append(positions.map { $0.map { row[$0] } ?? .empty }) }
            }
            return combined
        }
        var table = try run(args[0], steps: steps, depth: depth + 1)
        try charge(table)
        if function == "Table.ExpandTableColumn", (3...4).contains(args.count),
           let join = table.join, try Self.string(args[1]) == join.name {
            let fields = try Self.list(args[2]).map(Self.string)
            let names = args.count == 4 ? try Self.list(args[3]).map(Self.string) : fields
            return try expand(table, join: join, fields: fields, names: names)
        }
        guard table.join == nil else { throw Self.unsupported }
        if function == "Table.NestedJoin", (5...6).contains(args.count) {
            let right = try run(args[2], steps: steps, depth: depth + 1)
            try charge(right)
            let name = try Self.string(args[4])
            let kind = args.count == 6 ? args[5].joined(separator: " ") : "JoinKind.LeftOuter"
            let leftKeys = try Self.keys(args[1], in: table)
            let rightKeys = try Self.keys(args[3], in: right)
            guard right.join == nil, !table.columns.contains(name), leftKeys.count == rightKeys.count,
                  ["JoinKind.LeftOuter", "JoinKind.Inner", "JoinKind.FullOuter", "JoinKind.RightOuter",
                   "JoinKind.LeftAnti", "JoinKind.RightAnti"].contains(kind) else { throw Self.unsupported }
            table.join = QueryRows.Join(name: name, kind: kind, leftKeys: leftKeys, rightKeys: rightKeys,
                                        columns: right.columns, rows: right.rows)
            return table
        }
        if ["Table.Unpivot", "Table.UnpivotOtherColumns"].contains(function), args.count == 4 {
            return try unpivot(table, args: args, explicit: function == "Table.Unpivot")
        }
        if function == "Table.Pivot", (4...5).contains(args.count) {
            return try pivot(table, args: args)
        }
        if function == "Table.Distinct" && args.count == 1 {
            var seen: Set<[CellValue]> = []
            table.rows = table.rows.filter { seen.insert($0).inserted }
            return table
        }
        if function == "Table.Group", args.count == 3 {
            return try Self.grouped(table, by: args[1], aggregations: args[2])
        }
        if function == "Table.AddColumn", (3...4).contains(args.count), args[2].first == "each" {
            let name = try Self.string(args[1])
            let type = args.count == 4 ? args[3].joined(separator: " ") : "type any"
            guard !table.columns.contains(name), ["type number", "type any", "type nullable number"].contains(type)
            else { throw Self.unsupported }
            let compute = try Self.calculation(args[2].dropFirst(), in: table)
            table.columns.append(name)
            for i in table.rows.indices {
                let value = try compute(table.rows[i])
                table.rows[i].append(value)
            }
            return table
        }
        guard args.count == 2 else { throw Self.unsupported }
        let spec = args[1]
        switch function {
        case "Table.FirstN", "Table.Skip":
            guard spec.count == 1, let count = Int(spec.first ?? ""), count >= 0 else { throw Self.unsupported }
            table.rows = Array(function == "Table.Skip" ? table.rows.dropFirst(count) : table.rows.prefix(count))
        case "Table.SelectColumns", "Table.RemoveColumns", "Table.ReorderColumns":
            let names = try (spec.first == "{" ? Self.list(spec) : [spec]).map(Self.string)
            let chosen = try names.map(table.index)
            let selected = Set(chosen)
            guard selected.count == chosen.count else { throw Self.unsupported }
            let rest = table.columns.indices.filter { !selected.contains($0) }
            var order = function == "Table.RemoveColumns" ? rest : chosen
            if function == "Table.ReorderColumns" {
                var iterator = chosen.makeIterator()
                order = table.columns.indices.map { selected.contains($0) ? iterator.next() ?? $0 : $0 }
            }
            table.columns = order.map { table.columns[$0] }
            table.rows = table.rows.map { row in order.map { row[$0] } }
        case "Table.RenameColumns", "Table.TransformColumnTypes":
            let parts = try Self.list(spec)
            for pair in parts.first?.first == "{" ? try parts.map(Self.list) : [parts] {
                guard pair.count == 2 else { throw Self.unsupported }
                let column = try table.index(Self.string(pair[0]))
                if function == "Table.RenameColumns" {
                    table.columns[column] = try Self.string(pair[1])
                    guard Set(table.columns).count == table.columns.count else { throw Self.unsupported }
                } else {
                    let type = pair[1].joined(separator: " ")
                    guard ["Int64.Type", "type number", "type text", "type logical", "type any"].contains(type)
                    else { throw Self.unsupported }
                    for i in table.rows.indices {
                        table.rows[i][column] = try Self.convert(table.rows[i][column], to: type)
                    }
                }
            }
        case "Table.SelectRows":
            guard spec.first == "each" else { throw Self.unsupported }
            let predicate = try Self.predicate(spec.dropFirst(), table: table)
            table.rows = try table.rows.filter(predicate)
        case "Table.Sort":
            let parts = try Self.list(spec)
            let pairs = parts.first?.first == "{" ? try parts.map(Self.list) : [parts]
            for pair in pairs.reversed() {
                guard pair.count == 2, pair[1].count == 1, let direction = pair[1].first,
                      ["Order.Ascending", "Order.Descending"].contains(direction) else { throw Self.unsupported }
                let column = try table.index(Self.string(pair[0]))
                try table.rows.sort {
                    try Self.compare($0[column], $1[column]) == (direction == "Order.Ascending" ? -1 : 1)
                }
            }
        default: throw Self.unsupported
        }
        return table
    }

    private mutating func unpivot(_ table: QueryRows, args: [Tokens], explicit: Bool) throws -> QueryRows {
        let names = try Self.list(args[1]).map(Self.string)
        let selected = try names.map(table.index)
        let indices = Set(selected)
        guard indices.count == selected.count else { throw Self.unsupported }
        let rest = table.columns.indices.filter { !indices.contains($0) }
        let keys = explicit ? rest : selected
        let values = explicit ? selected : rest
        let columns = keys.map { table.columns[$0] } + (try args.suffix(2).map(Self.string))
        guard !values.isEmpty, Set(columns).count == columns.count else { throw Self.unsupported }
        var result = QueryRows(columns: columns, rows: [])
        for row in table.rows {
            let key = keys.map { row[$0] }
            for index in values where row[index] != .empty {
                guard result.rows.count < 1_000_000 / columns.count else { throw Self.unsupported }
                try charge(rows: 1, columns: columns.count)
                result.rows.append(key + [.text(table.columns[index]), row[index]])
            }
        }
        return result
    }

    private mutating func pivot(_ table: QueryRows, args: [Tokens]) throws -> QueryRows {
        let attribute = try table.index(Self.string(args[2]))
        let value = try table.index(Self.string(args[3]))
        let op = args.count == 5 ? args[4].joined(separator: " ") : "null"
        guard attribute != value, op == "null" || Self.aggregates.contains(op) else { throw Self.unsupported }
        let names: [String]
        if args[1].first == "{" {
            names = try Self.list(args[1]).map(Self.string)
        } else {
            guard args[0].count == 1, let step = args[0].first,
                  args[1].count == 7, args[1].starts(with: ["List.Distinct", "(", step]),
                  args[1].last == ")", try Self.field(args[1].dropFirst(3).dropLast(), in: table) == attribute
            else { throw Self.unsupported }
            var seen: Set<String> = []
            names = try table.rows.compactMap { row in
                guard case .text(let name) = row[attribute] else { throw Self.unsupported }
                return seen.insert(name).inserted ? name : nil
            }
        }
        let keys = table.columns.indices.filter { $0 != attribute && $0 != value }
        let columns = keys.map { table.columns[$0] } + names
        guard !names.isEmpty, columns.count <= 16_384, Set(columns).count == columns.count else { throw Self.unsupported }
        let offsets = Dictionary(uniqueKeysWithValues: zip(names, names.indices))
        var groups: [[CellValue]: Int] = [:]
        var rows: [[CellValue]] = []
        var cells: [Int: [Int]] = [:]
        for (index, row) in table.rows.enumerated() {
            guard case .text(let name) = row[attribute], let offset = offsets[name] else { throw Self.unsupported }
            let key = keys.map { row[$0] }
            let group = groups[key] ?? rows.count
            if group == rows.count {
                guard group < 1_000_000 / columns.count else { throw Self.unsupported }
                try charge(rows: 1, columns: columns.count)
                groups[key] = group
                rows.append(key + Array(repeating: .empty, count: names.count))
            }
            cells[group * columns.count + keys.count + offset, default: []].append(index)
        }
        for (cell, indices) in cells {
            let result: CellValue
            if op == "null" {
                guard indices.count == 1 else { throw Self.unsupported }
                result = table.rows[indices[0]][value]
            } else {
                result = try Self.aggregate(op, table: table, rows: indices, column: value)
            }
            rows[cell / columns.count][cell % columns.count] = result
        }
        return QueryRows(columns: columns, rows: rows)
    }

    private static func keys(_ spec: Tokens, in table: QueryRows) throws -> [Int] {
        let names = try (spec.first == "{" ? list(spec) : [spec]).map(string)
        guard Set(names).count == names.count else { throw unsupported }
        return try names.map(table.index)
    }

    private mutating func expand(_ left: QueryRows, join: QueryRows.Join, fields: [String], names: [String]) throws -> QueryRows {
        var result = QueryRows(columns: left.columns + names, rows: [])
        guard fields.count == names.count, Set(fields).count == fields.count,
              Set(result.columns).count == result.columns.count else { throw Self.unsupported }
        let selected = try fields.map { field in
            guard let i = join.columns.firstIndex(of: field) else { throw Self.unsupported }
            return i
        }
        try charge(rows: join.rows.count, columns: join.columns.count)
        let right = Dictionary(grouping: join.rows.indices) { i in join.rightKeys.map { join.rows[i][$0] } }
        let keepLeft = ["JoinKind.LeftOuter", "JoinKind.FullOuter", "JoinKind.LeftAnti"].contains(join.kind)
        let keepRight = ["JoinKind.RightOuter", "JoinKind.FullOuter", "JoinKind.RightAnti"].contains(join.kind)
        let anti = join.kind == "JoinKind.LeftAnti" || join.kind == "JoinKind.RightAnti"
        var seen: Set<[CellValue]> = []
        let limit = 1_000_000 / result.columns.count
        let blankRight = Array(repeating: CellValue.empty, count: fields.count)
        for row in left.rows {
            let key = join.leftKeys.map { row[$0] }
            if let matches = right[key] {
                if keepRight { seen.insert(key) }
                if anti { continue }
                guard matches.count <= limit - result.rows.count else { throw Self.unsupported }
                try charge(rows: matches.count, columns: result.columns.count)
                for i in matches { result.rows.append(row + selected.map { join.rows[i][$0] }) }
            } else if keepLeft {
                guard result.rows.count < limit else { throw Self.unsupported }
                try charge(rows: 1, columns: result.columns.count)
                result.rows.append(row + blankRight)
            }
        }
        if keepRight {
            let blankLeft = Array(repeating: CellValue.empty, count: left.columns.count)
            for row in join.rows where !seen.contains(join.rightKeys.map({ row[$0] })) {
                try charge(rows: 1, columns: result.columns.count)
                guard result.rows.count < limit else { throw Self.unsupported }
                result.rows.append(blankLeft + selected.map { row[$0] })
            }
        }
        return result
    }

    private mutating func charge(_ table: QueryRows) throws {
        try charge(rows: table.rows.count, columns: table.columns.count)
    }

    private mutating func charge(rows: Int, columns: Int) throws {
        budget -= max(1, rows) * max(1, columns)
        guard budget >= 0 else { throw Self.unsupported }
    }

    private static func field(_ tokens: Tokens, in table: QueryRows) throws -> Int {
        guard tokens.first == "[", tokens.last == "]" else { throw unsupported }
        let name = tokens.dropFirst().dropLast().joined(separator: " ")
        return try table.index(name.hasPrefix("#") ? String(name.dropFirst()) : name)
    }

    private static func calculation(_ tokens: Tokens, in table: QueryRows, depth: Int = 0) throws -> ([CellValue]) throws -> CellValue {
        guard depth < 24, !tokens.isEmpty else { throw unsupported }
        for operations in [["+", "-"], ["*", "/"]] {
            var level = 0
            for i in tokens.indices.reversed() {
                let token = tokens[i]
                if token == ")" || token == "]" { level += 1 }
                if token == "(" || token == "[" { level -= 1 }
                if level == 0 && i != tokens.startIndex && operations.contains(token) {
                    let left = try calculation(tokens[..<i], in: table, depth: depth + 1)
                    let right = try calculation(tokens[(i + 1)...], in: table, depth: depth + 1)
                    return { row in
                        let a = try left(row), b = try right(row)
                        if a.isEmpty || b.isEmpty { return .empty }
                        guard case .number(let x) = a, case .number(let y) = b else { throw unsupported }
                        let result: Double
                        switch token {
                        case "+": result = x + y
                        case "-": result = x - y
                        case "*": result = x * y
                        default: result = x / y
                        }
                        guard result.isFinite else { throw unsupported }
                        return .number(result)
                    }
                }
            }
        }
        if tokens.first == "(", tokens.last == ")" {
            return try calculation(tokens.dropFirst().dropLast(), in: table, depth: depth + 1)
        }
        if tokens.count == 1 || tokens.count == 2 && tokens.first == "-",
           let number = Double(tokens.joined()), number.isFinite { return { _ in .number(number) } }
        let index = try field(tokens, in: table)
        return { $0[index] }
    }

    private static let aggregates = ["List.Sum", "List.Average", "List.Min", "List.Max", "List.Count"]

    private static func aggregate(_ op: String, table: QueryRows, rows: [Int], column: Int) throws -> CellValue {
        if op == "List.Count" { return .number(Double(rows.count)) }
        let values = try rows.compactMap { row -> Double? in
            let value = table.rows[row][column]
            if value.isEmpty { return nil }
            guard case .number(let number) = value else { throw unsupported }
            return number
        }
        guard !values.isEmpty else { return .empty }
        if op == "List.Min", let value = values.min() { return .number(value) }
        if op == "List.Max", let value = values.max() { return .number(value) }
        let sum = values.reduce(0, +)
        guard sum.isFinite else { throw unsupported }
        return .number(op == "List.Average" ? sum / Double(values.count) : sum)
    }

    private static func grouped(_ table: QueryRows, by keys: Tokens, aggregations: Tokens) throws -> QueryRows {
        let names = try (keys.first == "{" ? list(keys) : [keys]).map(string)
        let indexes = try names.map(table.index)
        var result = QueryRows(columns: names, rows: [])
        var measures: [([Int]) throws -> CellValue] = []
        for item in try list(aggregations) {
            let pair = try list(item)
            guard (2...3).contains(pair.count), pair[1].first == "each" else { throw unsupported }
            if pair.count == 3 {
                guard ["type number", "type nullable number", "Int64.Type", "type any"].contains(pair[2].joined(separator: " "))
                else { throw unsupported }
            }
            result.columns.append(try string(pair[0]))
            let expression = pair[1].dropFirst()
            if expression.elementsEqual(["Table.RowCount", "(", "_", ")"]) {
                measures.append { .number(Double($0.count)) }
                continue
            }
            guard let op = expression.first, aggregates.contains(op),
                  expression.dropFirst().first == "(", expression.last == ")" else { throw unsupported }
            let column = try field(expression.dropFirst(2).dropLast(), in: table)
            measures.append { rows in
                try aggregate(op, table: table, rows: rows, column: column)
            }
        }
        guard Set(result.columns).count == result.columns.count, measures.count <= 256,
              table.rows.count <= 2_000_000 / result.columns.count else { throw unsupported }
        var groups: [[CellValue]: [Int]] = [:]
        var order: [[CellValue]] = []
        for (index, row) in table.rows.enumerated() {
            let key = indexes.map { row[$0] }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(index)
        }
        for key in order {
            let rows = groups[key] ?? []
            result.rows.append(key + (try measures.map { try $0(rows) }))
        }
        return result
    }

    private static func convert(_ value: CellValue, to type: String) throws -> CellValue {
        if value == .empty || type == "type any" { return value }
        switch type {
        case "type text":
            if case .boolean(let flag) = value { return .text(String(flag)) }
            return .text(value.stringValue)
        case "type logical":
            if case .text(let text) = value {
                guard let flag = Bool(text.lowercased()) else { throw unsupported }
                return .boolean(flag)
            }
            return .boolean(value.numericValue != 0)
        default:
            guard let number = value.numericValue, number.isFinite else { throw unsupported }
            if type == "Int64.Type" {
                let rounded = number.rounded(.toNearestOrEven)
                guard Int64(exactly: rounded) != nil else { throw unsupported }
                return .number(rounded)
            }
            return .number(number)
        }
    }

    private static func compare(_ lhs: CellValue, _ rhs: CellValue) throws -> Int {
        if lhs == rhs { return 0 }
        switch (lhs, rhs) {
        case (.empty, _): return -1
        case (_, .empty): return 1
        case (.number(let a), .number(let b)): return a < b ? -1 : 1
        case (.text(let a), .text(let b)): return a < b ? -1 : 1
        case (.boolean(let a), .boolean): return a ? 1 : -1
        default: throw unsupported
        }
    }

    private static func isWrapped(_ tokens: Tokens) -> Bool {
        guard tokens.count >= 2, tokens.first == "(", tokens.last == ")" else { return false }
        var level = 0
        for token in tokens.dropLast() {
            if token == "(" { level += 1 }
            if token == ")" { level -= 1 }
            if level == 0 { return false }
        }
        return true
    }

    private static func predicate(_ tokens: Tokens, table: QueryRows, depth: Int = 0) throws -> ([CellValue]) throws -> Bool {
        guard depth < 24 else { throw unsupported }
        let clauses = try split(tokens, separator: "or").map { group in
            try split(group, separator: "and").map { clause -> ([CellValue]) throws -> Bool in
                if isWrapped(clause) {
                    return try predicate(clause.dropFirst().dropLast(), table: table, depth: depth + 1)
                }
                guard clause.first == "[", let end = clause.firstIndex(of: "]") else { throw unsupported }
                let name = clause[..<end].dropFirst().joined(separator: " ")
                let column = try table.index(name.hasPrefix("#") ? String(name.dropFirst()) : name)
                let tail = clause[(end + 1)...]
                guard let op = tail.first, ["=", "<>", ">", "<", ">=", "<="].contains(op) else { throw unsupported }
                let literal = tail.dropFirst()
                let rhs: CellValue
                if literal.first?.first == "\"" { rhs = .text(try string(literal)) }
                else if literal.count == 1 && literal.first == "null" { rhs = .empty }
                else if literal.count == 1, let flag = Bool(literal.first ?? "") { rhs = .boolean(flag) }
                else if literal.count == 1 || (literal.count == 2 && literal.first == "-"),
                        let number = Double(literal.joined()), number.isFinite { rhs = .number(number) }
                else { throw unsupported }
                return { row in
                    let lhs = row[column]
                    if op == "=" { return lhs == rhs }
                    if op == "<>" { return lhs != rhs }
                    if lhs == .empty || rhs == .empty { return false }
                    let order = try compare(lhs, rhs)
                    switch op {
                    case ">": return order > 0
                    case "<": return order < 0
                    case ">=": return order >= 0
                    default: return order <= 0
                    }
                }
            }
        }
        return { row in try clauses.contains { group in try group.allSatisfy { try $0(row) } } }
    }
}
