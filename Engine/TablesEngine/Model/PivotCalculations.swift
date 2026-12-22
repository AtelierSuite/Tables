import Foundation

struct PivotCalculations {
    private struct Measure {
        var field: Int
        var expression: FormulaNode
        var inputs: Set<Int>
    }

    private final class Context: FormulaContext {
        let currentSheetName = ""
        var values: [String: FormulaValue] = [:]

        func resolveDefinedName(_ name: String, sheetName: String?) -> FormulaValue? { values[name.lowercased()] }
        func value(at address: CellAddress, sheetName: String?) -> CellValue { .error(.referenceError) }
        func bounds(forSheetNamed name: String?) -> (rows: Int, columns: Int)? { nil }
    }

    private var measures: [Measure] = []
    private(set) var sources: [Int] = []

    init?(fields: [PivotCacheField]) {
        var names: [String: Int] = [:]
        for (index, field) in fields.enumerated() {
            guard names.updateValue(index, forKey: field.name.lowercased()) == nil else { return nil }
        }
        var pending: [Measure] = []
        for (index, field) in fields.enumerated() where field.isDerived {
            guard let formula = field.formula, !field.isStored,
                  let measure = Self.parse(formula, field: index, names: names) else { return nil }
            pending.append(measure)
        }
        let stored = Set(fields.indices.filter { fields[$0].isStored })
        sources = Set(pending.flatMap(\.inputs)).intersection(stored).sorted()
        var available = stored
        while !pending.isEmpty {
            let count = pending.count
            pending.removeAll { measure in
                guard measure.inputs.isSubset(of: available) else { return false }
                available.insert(measure.field)
                measures.append(measure)
                return true
            }
            if pending.count == count { return nil }
        }
    }

    private static func parse(_ formula: String, field: Int, names: [String: Int]) -> Measure? {
        let body = formula.hasPrefix("=") ? String(formula.dropFirst()) : formula
        guard let tokens = try? FormulaLexer.tokenizeWithOffsets(body), tokens.count <= 512 else { return nil }
        let characters = Array(body)
        var expression = ""
        var inputs: Set<Int> = []
        for (index, part) in tokens.enumerated() {
            switch part.token {
            case .identifier(let name) where index + 1 < tokens.count && tokens[index + 1].token == .leftParenthesis:
                guard functions.contains(name.uppercased()) else { return nil }
            case .identifier(let name), .quotedName(let name):
                if let source = names[name.lowercased()] {
                    inputs.insert(source)
                    expression += "_field\(source) "
                    continue
                }
                guard case .identifier = part.token, ["TRUE", "FALSE"].contains(name.uppercased()) else { return nil }
            case .leftParenthesis, .rightParenthesis, .number, .string, .comma, .op, .percent, .error:
                break
            default: return nil
            }
            expression += String(characters[part.range]) + " "
        }
        guard let node = try? FormulaParser.parse(expression) else { return nil }
        return Measure(field: field, expression: node, inputs: inputs)
    }

    private static let functions: Set<String> = [
        "ABS", "AND", "AVERAGE", "CEILING", "CHOOSE", "COUNT", "COUNTA", "DATE", "DAY", "EXP", "FALSE", "FLOOR",
        "IF", "IFERROR", "IFNA", "INT", "ISERROR", "ISNA", "ISNUMBER", "LN", "LOG", "LOG10", "MAX", "MIN", "MOD",
        "MONTH", "NA", "NOT", "OR", "POWER", "PRODUCT", "ROUND", "ROUNDDOWN", "ROUNDUP", "SIGN", "SQRT", "SUM",
        "TRUE", "TRUNC", "YEAR",
    ]

    func evaluate(sums: [Double]) -> [Int: PivotValue] {
        let context = Context()
        for (field, sum) in zip(sources, sums) { context.values["_field\(field)"] = .number(sum) }
        let evaluator = FormulaEvaluator(context: context)
        var results: [Int: PivotValue] = [:]
        for measure in measures {
            let value = evaluator.evaluate(measure.expression).single
            context.values["_field\(measure.field)"] = .scalar(value)
            switch value {
            case .number(let number): results[measure.field] = .number(number)
            case .boolean(let flag): results[measure.field] = .boolean(flag)
            case .text(let string): results[measure.field] = .text(string)
            case .error(let error): results[measure.field] = .error(error.rawValue)
            case .empty: results[measure.field] = .blank
            }
        }
        return results
    }
}
