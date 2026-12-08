import Foundation

/// Which function's brackets the caret is inside while a formula is typed,
/// and which of its arguments is being written.
public enum FormulaCallContext {
    public struct Call: Hashable, Sendable {
        public var name: String
        /// The argument the caret is in, counted from zero.
        public var argument: Int
    }

    /// The innermost function call around `caret` (a character offset; the
    /// end of the text when nil). Nil outside a formula or outside any call.
    public static func call(in text: String, caret: Int? = nil) -> Call? {
        let characters = Array(text)
        let end = min(caret ?? characters.count, characters.count)
        guard characters.first == "=" else { return nil }
        var open: [Call] = []
        var word = ""
        var inString = false, inQuote = false, isEscaped = false
        var braces = 0
        // Inside the square brackets of a table reference, where a comma separates its parts.
        var brackets = 0
        for character in characters[1..<max(1, end)] {
            if inString {
                if character == "\"" { inString = false }
                continue
            }
            if inQuote {
                if character == "'" { inQuote = false }
                continue
            }
            if brackets > 0 {
                // An apostrophe makes the character after it part of a column's name.
                if isEscaped {
                    isEscaped = false
                } else if character == "'" {
                    isEscaped = true
                } else if character == "[" {
                    brackets += 1
                } else if character == "]" {
                    brackets -= 1
                }
                word = ""
                continue
            }
            switch character {
            case "[": brackets = 1
            case "\"": inString = true
            case "'": inQuote = true
            case "{": braces += 1
            case "}": braces = max(0, braces - 1)
            case "(": open.append(Call(name: word.uppercased(), argument: 0))
            case ")": if !open.isEmpty { open.removeLast() }
            case "," where braces == 0:
                if let last = open.indices.last { open[last].argument += 1 }
            default: break
            }
            if character.isLetter || character.isNumber || character == "_" || character == "." {
                word.append(character)
            } else {
                word = ""
            }
        }
        // Brackets that only group belong to the call around them.
        return open.last { !$0.name.isEmpty }
    }

    /// A function's syntax, such as `IF(test, [then], [else])`, cut around the
    /// argument numbered `argument`: what comes before it, the argument, and
    /// what follows. Past the last argument, a function that repeats its last
    /// one (`…`) stays on it.
    public static func parts(ofSyntax syntax: String, argument: Int) -> (before: String, current: String, after: String) {
        guard let opening = syntax.firstIndex(of: "("), let closing = syntax.lastIndex(of: ")"), opening < closing else {
            return (syntax, "", "")
        }
        let inner = syntax[syntax.index(after: opening)..<closing]
        var pieces = inner.components(separatedBy: ", ")
        let repeats = pieces.last.map { $0.contains("...") || $0.contains("…") } ?? false
        // The argument that repeats and the dots after it read as one.
        if repeats, pieces.count >= 2 {
            let dots = pieces.removeLast()
            pieces[pieces.count - 1] += ", " + dots
        }
        var index = argument
        if index >= pieces.count {
            guard repeats, !pieces.isEmpty else { return (syntax, "", "") }
            index = pieces.count - 1
        }
        guard pieces.indices.contains(index), !pieces[index].isEmpty else { return (syntax, "", "") }
        let current = pieces[index]
        let before = String(syntax[...opening]) + pieces[..<index].map { $0 + ", " }.joined()
        pieces.removeFirst(index + 1)
        let after = pieces.map { ", " + $0 }.joined() + String(syntax[closing...])
        return (before, current, after)
    }
}
