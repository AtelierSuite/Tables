import Foundation

/// The text Find looks for, read the way Excel reads it: `?` stands for any
/// one character and `*` for any run of them, and `~` before either, or
/// before itself, makes it the character it is.
struct FindPattern {
    private enum Token: Equatable {
        case literal([Character])
        case anyOne
        case anyRun
    }

    private let tokens: [Token]
    private let matchesCase: Bool
    /// The text to look for when nothing in it is a wildcard.
    let literal: String?

    init(_ query: String, matchesCase: Bool) {
        var tokens: [Token] = []
        var pending: [Character] = []
        func flush() {
            if !pending.isEmpty { tokens.append(.literal(pending)) }
            pending = []
        }
        var characters = Array(query)[...]
        while let character = characters.popFirst() {
            switch character {
            case "~":
                if let next = characters.first, "~*?".contains(next) {
                    pending.append(next)
                    characters.removeFirst()
                } else {
                    pending.append(character)
                }
            case "?":
                flush()
                tokens.append(.anyOne)
            case "*":
                flush()
                if tokens.last != .anyRun { tokens.append(.anyRun) }
            default:
                pending.append(character)
            }
        }
        flush()
        self.matchesCase = matchesCase
        if tokens.isEmpty {
            literal = ""
        } else if tokens.count == 1, case .literal(let text) = tokens[0] {
            literal = String(text)
        } else {
            literal = nil
        }
        self.tokens = matchesCase ? tokens : tokens.map { token in
            if case .literal(let text) = token { return .literal(text.map(Self.folded)) }
            return token
        }
    }

    private var compareOptions: String.CompareOptions { matchesCase ? [] : [.caseInsensitive] }

    /// Whether `text` holds the pattern, or is all of it when `whole`.
    func matches(_ text: String, whole: Bool) -> Bool {
        if let literal {
            return whole ? text.compare(literal, options: compareOptions) == .orderedSame
                : text.range(of: literal, options: compareOptions) != nil
        }
        let folded = folded(text)
        if whole { return end(ofMatchAt: 0, in: folded, whole: true) != nil }
        return (0...folded.count).contains { end(ofMatchAt: $0, in: folded, whole: false) != nil }
    }

    /// `text` with every stretch the pattern matches replaced, left to right.
    func replacing(in text: String, with replacement: String) -> String {
        if let literal {
            return text.replacingOccurrences(of: literal, with: replacement, options: compareOptions)
        }
        let original = Array(text)
        let folded = folded(text)
        var result = ""
        var copied = 0
        var position = 0
        while position < folded.count {
            guard let end = end(ofMatchAt: position, in: folded, whole: false), end > position else {
                position += 1
                continue
            }
            result += String(original[copied..<position]) + replacement
            copied = end
            position = end
        }
        return result + String(original[copied...])
    }

    /// The text as compared, character for character.
    private func folded(_ text: String) -> [Character] {
        matchesCase ? Array(text) : text.map(Self.folded)
    }

    private static func folded(_ character: Character) -> Character {
        let lowered = character.lowercased()
        return lowered.count == 1 ? lowered.first ?? character : character
    }

    /// Where the longest match starting at `start` ends, if there is one.
    private func end(ofMatchAt start: Int, in text: [Character], whole: Bool) -> Int? {
        // Places already found to lead nowhere, so runs of `*` stay cheap.
        var dead = Set<Int>()
        func match(_ token: Int, _ position: Int) -> Int? {
            guard token < tokens.count else { return !whole || position == text.count ? position : nil }
            let key = token * (text.count + 1) + position
            if dead.contains(key) { return nil }
            var found: Int?
            switch tokens[token] {
            case .literal(let wanted):
                if position + wanted.count <= text.count, text[position..<position + wanted.count].elementsEqual(wanted) {
                    found = match(token + 1, position + wanted.count)
                }
            case .anyOne:
                if position < text.count { found = match(token + 1, position + 1) }
            case .anyRun:
                var next = text.count
                while found == nil, next >= position {
                    found = match(token + 1, next)
                    next -= 1
                }
            }
            if found == nil { dead.insert(key) }
            return found
        }
        return match(0, start)
    }
}
