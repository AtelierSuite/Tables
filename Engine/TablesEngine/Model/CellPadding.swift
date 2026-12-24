import Foundation
#if canImport(CoreText)
import CoreText
#endif

extension CellStyle {
    /// The room between a cell's edges and its text at 100% zoom, across and
    /// down, where the cell's style doesn't set its own.
    public static let standardPadding = CGSize(width: 6, height: 2)

    /// The room left between the edges of `frame`, a cell drawn at `zoom`,
    /// and its text. A row too short for the padding its style sets gives up
    /// what it takes to leave the text a sliver, rather than hiding it.
    public func padding(in frame: CGRect, zoom: Double = 1) -> CGSize {
        guard let textInset else {
            return CGSize(width: Self.standardPadding.width * zoom, height: Self.standardPadding.height * zoom)
        }
        let inset = textInset * zoom
        return CGSize(width: inset, height: min(inset, max(0, (frame.height - 1) / 2)))
    }

    /// How tall Numbers makes a line of the cell's text: the font's ascent
    /// and descent, without the gap the font asks for between lines.
    var numbersLineHeight: Double {
        #if canImport(CoreText)
        if let font = coreTextFont { return CTFontGetAscent(font) + CTFontGetDescent(font) }
        #endif
        return fontSize * 1.2
    }

    #if canImport(CoreText)
    /// The cell's font, or nil when it isn't installed.
    private var coreTextFont: CTFont? {
        guard let name = displayFontName else { return nil }
        let font = CTFontCreateWithName(name as CFString, fontSize, nil)
        let names = [CTFontCopyPostScriptName(font), CTFontCopyFamilyName(font), CTFontCopyFullName(font)]
        guard names.contains(where: { ($0 as String).caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        var traits: CTFontSymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return font }
        return CTFontCreateCopyWithSymbolicTraits(font, fontSize, nil, traits, traits) ?? font
    }
    #endif

    /// How many lines `text` takes wrapped to `width`.
    func wrappedLineCount(of text: String, width: Double) -> Int {
        let paragraphs = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard width > 0 else { return paragraphs.count }
        #if canImport(CoreText)
        if let font = coreTextFont {
            return paragraphs.reduce(0) { count, paragraph in
                let string = NSAttributedString(
                    string: String(paragraph), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
                )
                let typesetter = CTTypesetterCreateWithAttributedString(string)
                var start = 0, lines = 0
                while start < string.length {
                    start += max(1, CTTypesetterSuggestLineBreak(typesetter, start, width))
                    lines += 1
                }
                return count + max(1, lines)
            }
        }
        #endif
        return paragraphs.reduce(0) {
            $0 + max(1, Int((Double($1.count) * fontSize * 0.62 / width).rounded(.up)))
        }
    }
}
