import Foundation

/// Numbers' number formats, `TSK.FormatStructArchive`s, as the Excel format
/// codes Tables shows cells in and saves them with.
///
/// A cell keeps a key into its table's list of formats for each kind of
/// value it could hold — one for numbers, one for currency, one for dates
/// and so on — and the one for the kind it holds is the one shown.
enum NumbersFormats {
    /// Values of a format's `format_type`.
    enum FormatType {
        static let decimal: UInt64 = 256
        static let currency: UInt64 = 257
        static let percentage: UInt64 = 258
        static let scientific: UInt64 = 259
        static let text: UInt64 = 260
        static let date: UInt64 = 261
    }

    /// Fields of a `TSK.FormatStructArchive`.
    enum Field {
        static let type = 1
        static let decimalPlaces = 2
        static let currencyCode = 3
        static let negativeStyle = 4
        static let showsThousandsSeparator = 5
        static let usesAccountingStyle = 6
        static let dateTimeFormat = 14
    }

    /// Fields of a cell's storage holding a key into the table's formats,
    /// for the kind of value that format is for.
    enum StorageField {
        static let number: UInt32 = 0x2000
        static let currency: UInt32 = 0x4000
        static let date: UInt32 = 0x8000
    }

    /// The storage field whose format a cell of `type` is shown in, or nil
    /// for a kind of value Tables shows its own way.
    static func storageField(forCellType type: UInt8) -> UInt32? {
        switch type {
        case NumbersCellStorage.CellType.number: return StorageField.number
        case NumbersCellStorage.CellType.currency: return StorageField.currency
        case NumbersCellStorage.CellType.date: return StorageField.date
        default: return nil
        }
    }

    /// Decimal places at or above this mean "as many as the value needs".
    private static let automaticDecimalPlaces: UInt64 = 253

    /// The Excel format code for `format`, or nil for one Tables has no
    /// code for. `language` is the document's, which names its months.
    static func code(for format: ProtobufMessage, language: String?) -> String? {
        let decimals = format.uint(Field.decimalPlaces).flatMap { $0 < automaticDecimalPlaces ? Int($0) : nil }
        let grouped = format.bool(Field.showsThousandsSeparator)
        switch format.uint(Field.type) {
        case FormatType.decimal:
            let body = decimals.map { digits(decimals: $0, grouped: grouped) }
                ?? (grouped ? "#,##0.##########" : "General")
            return body == "General" ? body : signed(body, style: format.uint(Field.negativeStyle))
        case FormatType.currency:
            let code = format.string(Field.currencyCode) ?? "USD"
            let places = decimals ?? (zeroDecimalCurrencies.contains(code) ? 0 : 2)
            let symbol = "\"\(currencySymbol(code))\"" + (format.bool(Field.usesAccountingStyle) ? "* " : "")
            return signed(symbol + digits(decimals: places, grouped: grouped), style: format.uint(Field.negativeStyle))
        case FormatType.percentage:
            return digits(decimals: decimals ?? 0, grouped: grouped) + "%"
        case FormatType.scientific:
            return digits(decimals: decimals ?? 2, grouped: false) + "E+00"
        case FormatType.text:
            return "@"
        case FormatType.date:
            return format.string(Field.dateTimeFormat).flatMap { excelDateCode(fromUnicodePattern: $0, language: language) }
        default:
            return nil
        }
    }

    /// The Numbers format showing a number as `code` does, or nil for a code
    /// no number, currency, percentage or scientific format reads as.
    static func format(forCode code: String) -> ProtobufMessage? {
        var format = ProtobufMessage()
        if code == "General" || code == "#,##0.##########" {
            format.set(Field.type, uint: FormatType.decimal)
            format.set(Field.decimalPlaces, uint: automaticDecimalPlaces)
            format.set(Field.showsThousandsSeparator, bool: code != "General")
            return format
        }
        let sections = code.components(separatedBy: ";")
        guard sections.count <= 2 else { return nil }
        let body = sections[0]

        if sections.count == 1, body.hasSuffix("%"), let (places, grouped) = parseDigits(body.dropLast()) {
            format.set(Field.type, uint: FormatType.percentage)
            format.set(Field.decimalPlaces, uint: UInt64(places))
            format.set(Field.showsThousandsSeparator, bool: grouped)
            return format
        }
        if sections.count == 1, body.hasSuffix("E+00"), let (places, grouped) = parseDigits(body.dropLast(4)), !grouped {
            format.set(Field.type, uint: FormatType.scientific)
            format.set(Field.decimalPlaces, uint: UInt64(places))
            return format
        }

        var negativeStyle: UInt64 = 0
        if sections.count == 2 {
            switch sections[1] {
            case "[Red]\(body)": negativeStyle = 1
            case "(\(body))": negativeStyle = 2
            case "[Red](\(body))": negativeStyle = 3
            default: return nil
            }
        }

        var rest = Substring(body)
        var symbol: String?
        if rest.hasPrefix("\"") {
            let afterQuote = rest.dropFirst()
            guard let close = afterQuote.firstIndex(of: "\"") else { return nil }
            symbol = String(afterQuote[..<close])
            rest = afterQuote[afterQuote.index(after: close)...]
        } else if rest.hasPrefix("$") {
            symbol = "$"
            rest = rest.dropFirst()
        }
        let accounting = symbol != nil && rest.hasPrefix("* ")
        if accounting { rest = rest.dropFirst(2) }
        guard let (places, grouped) = parseDigits(rest) else { return nil }

        if let symbol {
            guard let currency = currencyCode(forSymbol: symbol) else { return nil }
            format.set(Field.type, uint: FormatType.currency)
            format.set(Field.currencyCode, bytes: Array(currency.utf8))
            format.set(Field.usesAccountingStyle, bool: accounting)
        } else {
            format.set(Field.type, uint: FormatType.decimal)
        }
        format.set(Field.decimalPlaces, uint: UInt64(places))
        format.set(Field.negativeStyle, uint: negativeStyle)
        format.set(Field.showsThousandsSeparator, bool: grouped)
        return format
    }

    /// The decimal places and grouping of `#,##0.00`-style digits.
    private static func parseDigits(_ text: Substring) -> (places: Int, grouped: Bool)? {
        let grouped = text.hasPrefix("#,##0")
        guard grouped || text.hasPrefix("0") else { return nil }
        let fraction = text.dropFirst(grouped ? 5 : 1)
        if fraction.isEmpty { return (0, grouped) }
        let zeros = fraction.dropFirst()
        guard fraction.first == ".", !zeros.isEmpty, zeros.allSatisfy({ $0 == "0" }) else { return nil }
        return (zeros.count, grouped)
    }

    private static let currencyCodesBySymbol: [String: String] = {
        var codes: [String: String] = ["￥": "JPY"]
        for code in Locale.commonISOCurrencyCodes.reversed() { codes[currencySymbol(code)] = code }
        for code in ["CNY", "EUR", "GBP", "JPY", "USD"] { codes[currencySymbol(code)] = code }
        return codes
    }()

    /// The currency `symbol` stands for, as `currencySymbol(_:)` writes it.
    static func currencyCode(forSymbol symbol: String) -> String? {
        if symbol.count == 3, Locale.commonISOCurrencyCodes.contains(symbol) { return symbol }
        return currencyCodesBySymbol[symbol]
    }

    private static func digits(decimals: Int, grouped: Bool) -> String {
        (grouped ? "#,##0" : "0") + (decimals > 0 ? "." + String(repeating: "0", count: decimals) : "")
    }

    /// `body` with the way Numbers shows negative numbers in it: with a
    /// minus sign, in red, in parentheses, or in red parentheses.
    private static func signed(_ body: String, style: UInt64?) -> String {
        switch style {
        case 1: return "\(body);[Red]\(body)"
        case 2: return "\(body);(\(body))"
        case 3: return "\(body);[Red](\(body))"
        default: return body
        }
    }

    /// Currencies whose amounts have no minor unit.
    private static let zeroDecimalCurrencies: Set<String> = ["JPY", "KRW", "VND", "CLP", "ISK", "HUF", "TWD", "XAF", "XOF", "XPF"]

    /// How Numbers writes a currency: its symbol where it has a well-known
    /// one, its code otherwise.
    static func currencySymbol(_ code: String) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        return formatter.currencySymbol ?? code
    }

    // MARK: - Dates

    /// Languages whose month names are the month's number and a counter
    /// word, so `MMMM` comes out as `10月` rather than `October`.
    private static let numberedMonths: [String: String] = ["ja": "月", "zh": "月", "ko": "월"]

    /// A Unicode date pattern, as Numbers keeps one, in Excel's tokens.
    /// Everything that isn't a date or time field is quoted as it stands.
    static func excelDateCode(fromUnicodePattern pattern: String, language: String?) -> String? {
        let characters = Array(pattern)
        let counter = language.flatMap { numberedMonths[String($0.prefix(2))] }
        var code = ""
        var literal = ""
        func flushLiteral() {
            guard !literal.isEmpty else { return }
            code += "\"" + literal.replacingOccurrences(of: "\"", with: "") + "\""
            literal = ""
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "'" {
                // Quoted text, where '' is an apostrophe.
                index += 1
                if index < characters.count, characters[index] == "'" {
                    literal.append("'")
                    index += 1
                    continue
                }
                while index < characters.count, characters[index] != "'" {
                    literal.append(characters[index])
                    index += 1
                }
                index += 1
                continue
            }
            guard character.isASCII, character.isLetter else {
                if " -/:.,".contains(character) {
                    flushLiteral()
                    code.append(character)
                } else {
                    literal.append(character)
                }
                index += 1
                continue
            }
            var count = 1
            while index + count < characters.count, characters[index + count] == character { count += 1 }
            index += count
            let token: String?
            switch character {
            case "y", "u", "Y":
                token = count == 2 ? "yy" : "yyyy"
            case "M", "L":
                if count >= 3, let counter {
                    flushLiteral()
                    code += "m"
                    literal += counter
                    continue
                }
                token = String(repeating: "m", count: min(count, 5))
            case "d":
                token = count >= 2 ? "dd" : "d"
            case "E", "e", "c":
                token = count >= 4 ? "dddd" : "ddd"
            case "H", "k":
                token = count >= 2 ? "hh" : "h"
            case "h", "K":
                token = count >= 2 ? "hh" : "h"
            case "m":
                token = count >= 2 ? "mm" : "m"
            case "s":
                token = count >= 2 ? "ss" : "s"
            case "S":
                token = "." + String(repeating: "0", count: min(count, 3))
            case "a":
                token = "AM/PM"
            default:
                // Eras, quarters, weeks and zones have no Excel token.
                token = nil
            }
            guard let token else { continue }
            flushLiteral()
            code += token
        }
        flushLiteral()
        return CellFormatter.isDateFormat(code) ? code : nil
    }
}
