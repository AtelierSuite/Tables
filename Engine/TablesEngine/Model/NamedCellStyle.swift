import Foundation

/// One of the workbook's named cell styles, such as Normal, Heading 1 or Good,
/// with the format it applies. OOXML's `<cellStyle>` and the `<cellStyleXfs>`
/// entry it names.
public struct NamedCellStyle: Hashable, Sendable {
    public var name: String
    /// Excel's number for a built-in style, `builtinId`: 0 is Normal.
    public var builtinID: Int?
    /// The outline level of a row or column level style, `iLevel`.
    public var outlineLevel: Int?
    public var isHidden = false
    /// A built-in style the user changed, `customBuiltin`.
    public var isCustomizedBuiltin = false
    public var format: CellStyle
    /// Which parts of the format the style sets, as its `apply…` attributes.
    public var appliedParts: [String: String] = [:]

    public init(name: String, builtinID: Int? = nil, format: CellStyle = .default) {
        self.name = name
        self.builtinID = builtinID
        self.format = format
    }

    public var isNormal: Bool { builtinID == 0 }
}
