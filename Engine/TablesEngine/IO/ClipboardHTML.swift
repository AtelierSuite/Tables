import Foundation

/// Cells as an HTML table, the form other apps copy and paste formatted cells in.
public enum ClipboardHTML {
    private static let cellLimit = 50_000

    // MARK: Writing

    public static func html(for range: CellRange, in sheet: Worksheet) -> String? {
        let box = range.normalized
        guard Int64(box.rowRange.count) * Int64(box.columnRange.count) <= Int64(cellLimit) else { return nil }
        var html = "<table>"
        for row in box.rowRange {
            html += "<tr>"
            for column in box.columnRange {
                let cell = sheet[CellAddress(row: row, column: column)]
                let style = declarations(for: cell.styleWithoutRuns)
                let text = escaped(CellFormatter.displayText(for: cell)).replacingOccurrences(of: "\n", with: "<br>")
                html += style.isEmpty ? "<td>\(text)</td>" : "<td style=\"\(style)\">\(text)</td>"
            }
            html += "</tr>"
        }
        return html + "</table>"
    }

    private static func declarations(for style: CellStyle) -> String {
        var parts: [String] = []
        if style.isBold { parts.append("font-weight:bold") }
        if style.isItalic { parts.append("font-style:italic") }
        let lines = [style.isUnderlined ? "underline" : nil, style.isStruckThrough ? "line-through" : nil].compactMap { $0 }
        if !lines.isEmpty { parts.append("text-decoration:" + lines.joined(separator: " ")) }
        if let color = style.textColorHex, color.count >= 6 { parts.append("color:#" + color.suffix(6)) }
        if let color = style.fillColorHex, color.count >= 6 { parts.append("background-color:#" + color.suffix(6)) }
        switch style.horizontalAlignment {
        case .automatic: break
        case .leading: parts.append("text-align:left")
        case .center: parts.append("text-align:center")
        case .trailing: parts.append("text-align:right")
        }
        return parts.joined(separator: ";")
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Reading

    /// The first table in `html` as cells, each taking what formatting the
    /// table gives it over the style `inheriting` returns for its place.
    /// Nil when there is no table.
    public static func cells(from html: String, inheriting: (_ row: Int, _ column: Int) -> CellStyle) -> [[Cell]]? {
        var reader = Reader(html)
        guard let rows = reader.rows(), !rows.isEmpty else { return nil }
        return rows.enumerated().map { rowOffset, row in
            row.enumerated().map { columnOffset, field in
                var style = inheriting(rowOffset, columnOffset)
                field.look.apply(to: &style)
                return CellInputParser.cell(from: field.text, inheriting: style)
            }
        }
    }

    struct Look {
        var isBold: Bool?
        var isItalic: Bool?
        var isUnderlined: Bool?
        var isStruckThrough: Bool?
        var textColor: String?
        var fillColor: String?
        var alignment: HorizontalTextAlignment?

        func apply(to style: inout CellStyle) {
            if let isBold { style.isBold = isBold }
            if let isItalic { style.isItalic = isItalic }
            if let isUnderlined { style.isUnderlined = isUnderlined }
            if let isStruckThrough { style.isStruckThrough = isStruckThrough }
            if let textColor { style.textColorHex = textColor }
            if let fillColor { style.fillColorHex = fillColor }
            if let alignment { style.horizontalAlignment = alignment }
        }

        mutating func take(css: String) {
            for declaration in css.split(separator: ";") {
                let pair = declaration.split(separator: ":", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let name = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let value = pair[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    .replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
                switch name {
                case "font-weight":
                    if let weight = Int(value) { isBold = weight >= 600 } else { isBold = value.hasPrefix("bold") }
                case "font-style": isItalic = value == "italic" || value == "oblique"
                case "text-decoration", "text-decoration-line":
                    if value.contains("underline") { isUnderlined = true }
                    if value.contains("line-through") { isStruckThrough = true }
                    if value == "none" { (isUnderlined, isStruckThrough) = (false, false) }
                case "color": if let color = ClipboardHTML.color(value) { textColor = color }
                case "background", "background-color":
                    if let color = ClipboardHTML.color(value) { fillColor = color }
                case "text-align":
                    switch value {
                    case "left", "start": alignment = .leading
                    case "center": alignment = .center
                    case "right", "end": alignment = .trailing
                    default: break
                    }
                default: break
                }
            }
        }
    }

    private static let namedColors: [String: String] = [
        "black": "000000", "white": "FFFFFF", "red": "FF0000", "green": "008000", "blue": "0000FF",
        "yellow": "FFFF00", "orange": "FFA500", "purple": "800080", "gray": "808080", "grey": "808080",
        "silver": "C0C0C0", "maroon": "800000", "navy": "000080", "teal": "008080", "lime": "00FF00",
        "aqua": "00FFFF", "cyan": "00FFFF", "fuchsia": "FF00FF", "magenta": "FF00FF", "olive": "808000",
        "pink": "FFC0CB", "brown": "A52A2A",
    ]

    /// A CSS colour as opaque ARGB; nil for one that shows nothing or is not understood.
    static func color(_ css: String) -> String? {
        let value = css.split(separator: " ").first.map(String.init) ?? css
        let whole = css.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("#") {
            let digits = value.dropFirst().uppercased()
            guard digits.allSatisfy(\.isHexDigit) else { return nil }
            if digits.count == 3 { return "FF" + digits.map { "\($0)\($0)" }.joined() }
            if digits.count == 6 { return "FF" + digits }
            if digits.count == 8 { return digits.hasSuffix("00") ? nil : "FF" + digits.prefix(6) }
            return nil
        }
        if whole.hasPrefix("rgb"), let open = whole.firstIndex(of: "("), let close = whole[open...].firstIndex(of: ")") {
            let numbers = whole[whole.index(after: open)..<close]
                .split(whereSeparator: { ", /".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard numbers.count >= 3 else { return nil }
            if numbers.count >= 4, let alpha = Double(numbers[3]), alpha == 0 { return nil }
            let channels = numbers.prefix(3).compactMap { Double($0) }.filter { !$0.isNaN }
                .map { Int(min(max($0.rounded(), 0), 255)) }
            guard channels.count == 3 else { return nil }
            return "FF" + channels.map { String(format: "%02X", $0) }.joined()
        }
        return namedColors[value].map { "FF" + $0 }
    }

    /// A reader forgiving enough for the tables Excel, Numbers, Google
    /// Sheets and browsers put on the clipboard.
    struct Reader {
        struct Field {
            var text = ""
            var look = Look()
        }

        private let characters: [Character]
        private var index = 0
        private var classes: [String: String] = [:]

        init(_ html: String) {
            characters = Array(html)
        }

        mutating func rows() -> [[Field]]? {
            var rows: [[Field]] = []
            var row: [Field]?
            var field: Field?
            var pendingSpace = false
            var tableDepth = 0
            var sawTable = false
            var padding = 0
            var occupiedUntil: [Int: Int] = [:]

            func finishField() {
                guard var done = field else { return }
                done.text = done.text.trimmingCharacters(in: .whitespaces)
                row?.append(done)
                row?.append(contentsOf: Array(repeating: Field(), count: padding))
                padding = 0
                field = nil
            }
            func finishRow() {
                finishField()
                if let done = row { rows.append(done) }
                row = nil
            }

            while index < characters.count {
                let character = characters[index]
                if character == "<" {
                    guard let tag = readTag() else { continue }
                    switch (tag.name, tag.isClosing) {
                    case ("style", false):
                        takeStyleSheet(readRawText(until: "style"))
                    case ("script", false):
                        _ = readRawText(until: "script")
                    case ("table", false):
                        tableDepth += 1
                        if tableDepth == 1 {
                            guard !sawTable else { return finished(rows) }
                            sawTable = true
                        }
                    case ("table", true):
                        if tableDepth == 1 {
                            finishRow()
                            return finished(rows)
                        }
                        tableDepth = max(0, tableDepth - 1)
                    case ("tr", false) where tableDepth == 1:
                        finishRow()
                        row = []
                    case ("tr", true) where tableDepth == 1:
                        finishRow()
                    case ("td", false) where tableDepth == 1, ("th", false) where tableDepth == 1:
                        finishField()
                        if row == nil { row = [] }
                        while let column = row?.count, (occupiedUntil[column] ?? 0) > rows.count { row?.append(Field()) }
                        var started = Field()
                        if tag.name == "th" { started.look.isBold = true }
                        take(tag, into: &started.look, isCell: true)
                        field = started
                        pendingSpace = false
                        if let span = tag.attributes["colspan"].flatMap({ Int($0) }), span > 1, span <= 256 {
                            padding = span - 1
                        }
                        if let span = tag.attributes["rowspan"].flatMap(Int.init), span > 1, let start = row?.count {
                            for column in start...(start + padding) { occupiedUntil[column] = rows.count + min(span, 65534) }
                        }
                    case ("td", true) where tableDepth == 1, ("th", true) where tableDepth == 1:
                        finishField()
                    case ("br", _):
                        field?.text.append("\n")
                        pendingSpace = false
                    case ("b", false), ("strong", false): field?.look.isBold = true
                    case ("i", false), ("em", false): field?.look.isItalic = true
                    case ("u", false): field?.look.isUnderlined = true
                    case ("s", false), ("strike", false), ("del", false): field?.look.isStruckThrough = true
                    case ("font", false):
                        if let color = tag.attributes["color"].flatMap({ ClipboardHTML.color($0.lowercased()) }) {
                            field?.look.textColor = color
                        }
                    case ("span", false), ("div", false), ("p", false), ("a", false):
                        if var look = field?.look {
                            take(tag, into: &look, isCell: false)
                            field?.look = look
                        }
                    default: break
                    }
                    continue
                }
                index += 1
                guard field != nil, tableDepth == 1 else { continue }
                if character.isWhitespace {
                    pendingSpace = true
                    continue
                }
                if pendingSpace, field?.text.isEmpty == false, field?.text.last != "\n" { field?.text.append(" ") }
                pendingSpace = false
                if character == "&" {
                    field?.text.append(readEntity())
                } else {
                    field?.text.append(character)
                }
            }
            finishRow()
            return finished(rows)
        }

        private func finished(_ rows: [[Field]]) -> [[Field]]? {
            let width = rows.map(\.count).max() ?? 0
            guard width > 0 else { return nil }
            return rows.map { $0 + Array(repeating: Field(), count: width - $0.count) }
        }

        private func take(_ tag: Tag, into look: inout Look, isCell: Bool) {
            for name in (tag.attributes["class"] ?? "").split(separator: " ") {
                if let css = classes[name.lowercased()] { look.take(css: css) }
            }
            if isCell, let color = tag.attributes["bgcolor"].flatMap({ ClipboardHTML.color($0.lowercased()) }) {
                look.fillColor = color
            }
            if isCell, let align = tag.attributes["align"] { look.take(css: "text-align:" + align) }
            if let css = tag.attributes["style"] {
                var own = Look()
                own.take(css: css)
                if !isCell { own.fillColor = nil; own.alignment = nil }
                look.merge(own)
            }
        }

        /// Keeps the rules for single classes, which is how Excel styles its cells.
        private mutating func takeStyleSheet(_ text: String) {
            var rest = Substring(text)
            while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
                let selectors = rest[..<open].split(separator: ",")
                let body = String(rest[rest.index(after: open)..<close])
                for selector in selectors {
                    let name = selector.trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: "-->").last ?? ""
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("."), !trimmed.dropFirst().contains(where: { " .:>#[".contains($0) }) {
                        classes[trimmed.dropFirst().lowercased(), default: ""] += ";" + body
                    }
                }
                rest = rest[rest.index(after: close)...]
            }
        }

        struct Tag {
            var name: String
            var isClosing: Bool
            var attributes: [String: String]
        }

        /// Reads the tag at the cursor and steps past it. Nil for a comment
        /// or a stray angle bracket, which are stepped past too.
        private mutating func readTag() -> Tag? {
            if matches("<!--") {
                while index < characters.count, !matches("-->") { index += 1 }
                index = min(index + 3, characters.count)
                return nil
            }
            var cursor = index + 1
            var isClosing = false
            if cursor < characters.count, characters[cursor] == "/" {
                isClosing = true
                cursor += 1
            }
            var name = ""
            while cursor < characters.count, characters[cursor].isLetter || characters[cursor].isNumber || characters[cursor] == ":" {
                name.append(characters[cursor])
                cursor += 1
            }
            guard !name.isEmpty || isClosing || (cursor < characters.count && "!?".contains(characters[cursor])) else {
                index += 1
                return nil
            }
            var attributes: [String: String] = [:]
            while cursor < characters.count, characters[cursor] != ">" {
                if characters[cursor].isWhitespace || characters[cursor] == "/" {
                    cursor += 1
                    continue
                }
                var key = ""
                while cursor < characters.count, !characters[cursor].isWhitespace, !"=>".contains(characters[cursor]) {
                    key.append(characters[cursor])
                    cursor += 1
                }
                while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
                var value = ""
                if cursor < characters.count, characters[cursor] == "=" {
                    cursor += 1
                    while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
                    if cursor < characters.count, characters[cursor] == "\"" || characters[cursor] == "'" {
                        let quote = characters[cursor]
                        cursor += 1
                        while cursor < characters.count, characters[cursor] != quote {
                            value.append(characters[cursor])
                            cursor += 1
                        }
                        cursor += 1
                    } else {
                        while cursor < characters.count, !characters[cursor].isWhitespace, characters[cursor] != ">" {
                            value.append(characters[cursor])
                            cursor += 1
                        }
                    }
                }
                if !key.isEmpty { attributes[key.lowercased()] = value }
            }
            index = min(cursor + 1, characters.count)
            return Tag(name: name.lowercased(), isClosing: isClosing, attributes: attributes)
        }

        private func matches(_ text: String) -> Bool {
            let wanted = Array(text)
            guard index + wanted.count <= characters.count else { return false }
            return Array(characters[index..<(index + wanted.count)]) == wanted
        }

        private mutating func readRawText(until name: String) -> String {
            let closing = Array("</" + name)
            var text = ""
            while index < characters.count {
                if characters[index] == "<", index + closing.count <= characters.count,
                   String(characters[index..<(index + closing.count)]).lowercased() == String(closing) {
                    while index < characters.count, characters[index] != ">" { index += 1 }
                    index = min(index + 1, characters.count)
                    break
                }
                text.append(characters[index])
                index += 1
            }
            return text
        }

        private static let entities: [String: Character] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
            "yen": "¥", "copy": "©", "reg": "®", "euro": "€", "pound": "£", "times": "×", "middot": "·",
        ]

        /// Reads the entity whose ampersand was just stepped past.
        private mutating func readEntity() -> Character {
            var name = ""
            var cursor = index
            while cursor < characters.count, cursor - index < 10, characters[cursor] != ";" {
                guard characters[cursor].isLetter || characters[cursor].isNumber || characters[cursor] == "#" else { return "&" }
                name.append(characters[cursor])
                cursor += 1
            }
            guard cursor < characters.count, characters[cursor] == ";" else { return "&" }
            var found: Character?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                found = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map(Character.init)
            } else if name.hasPrefix("#") {
                found = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map(Character.init)
            } else {
                found = Self.entities[name]
            }
            guard let found else { return "&" }
            index = cursor + 1
            return found
        }
    }
}

extension ClipboardHTML.Look {
    mutating func merge(_ other: ClipboardHTML.Look) {
        if let value = other.isBold { isBold = value }
        if let value = other.isItalic { isItalic = value }
        if let value = other.isUnderlined { isUnderlined = value }
        if let value = other.isStruckThrough { isStruckThrough = value }
        if let value = other.textColor { textColor = value }
        if let value = other.fillColor { fillColor = value }
        if let value = other.alignment { alignment = value }
    }
}
