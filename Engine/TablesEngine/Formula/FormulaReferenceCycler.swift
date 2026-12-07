import Foundation

/// Turns the reference at the caret through its four forms, as F4 does in
/// Excel: `A1`, `$A$1`, `A$1`, `$A1` and back.
public enum FormulaReferenceCycler {
    /// The formula with the reference touching `caret` in its next form, and
    /// the caret at that reference's end; nil when the text is not a formula
    /// or no cell reference is there. `caret` counts characters.
    public static func cycled(_ text: String, caret: Int) -> (text: String, caret: Int)? {
        guard text.hasPrefix("=") else { return nil }
        let characters = Array(text)
        let touching = FormulaReferenceScanner.references(in: text).filter {
            $0.range.lowerBound <= caret && caret <= $0.range.upperBound
        }
        // Between two references, the one the caret has just passed.
        guard let reference = touching.last(where: { $0.range.upperBound == caret }) ?? touching.first else { return nil }
        let whole = String(characters[reference.range])
        let split = whole.lastIndex(of: "!").map { whole.index(after: $0) } ?? whole.startIndex
        let corners = whole[split...].split(separator: ":", omittingEmptySubsequences: false).map(Corner.init)
        guard let first = corners.first.flatMap({ $0 }), !corners.contains(where: { $0 == nil }) else { return nil }

        let next: (column: Bool, row: Bool)
        switch (first.isColumnAnchored, first.isRowAnchored) {
        case (false, false): next = (true, true)
        case (true, true): next = (false, true)
        case (false, true): next = (true, false)
        case (true, false): next = (false, false)
        }
        let rewritten = String(whole[..<split]) + corners.compactMap { $0 }.map {
            (next.column ? "$" : "") + $0.column + (next.row ? "$" : "") + $0.row
        }.joined(separator: ":")
        let result = String(characters[..<reference.range.lowerBound]) + rewritten
            + String(characters[reference.range.upperBound...])
        return (result, reference.range.lowerBound + rewritten.count)
    }

    /// One corner of a reference: `B`, `12`, and whether each is anchored.
    private struct Corner: Equatable {
        var column: String
        var row: String
        var isColumnAnchored: Bool
        var isRowAnchored: Bool

        init?(_ text: Substring) {
            var rest = text
            isColumnAnchored = rest.first == "$"
            if isColumnAnchored { rest.removeFirst() }
            let letters = rest.prefix { $0.isLetter && $0.isASCII }
            rest = rest.dropFirst(letters.count)
            isRowAnchored = rest.first == "$"
            if isRowAnchored { rest.removeFirst() }
            guard !letters.isEmpty, !rest.isEmpty, rest.allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
            column = String(letters)
            row = String(rest)
        }
    }
}
