import Foundation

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
}
