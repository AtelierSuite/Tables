import Foundation

extension Worksheet {
    /// Where Command- or Control-arrow lands from `origin`, one line at a time by
    /// `rowStep` and `columnStep`: the far end of the filled block it is in,
    /// or the next filled cell past a gap, or the sheet's edge when there is none.
    public func dataEdge(from origin: CellAddress, rowStep: Int, columnStep: Int) -> CellAddress {
        func inside(_ address: CellAddress) -> Bool {
            address.row >= 0 && address.column >= 0 && address.row < rowCount && address.column < columnCount
        }
        func filled(_ address: CellAddress) -> Bool { !self[address].isBlank }
        func after(_ address: CellAddress) -> CellAddress {
            CellAddress(row: address.row + rowStep, column: address.column + columnStep)
        }
        var current = origin
        var next = after(current)
        guard inside(next) else { return origin }
        if filled(current) && filled(next) {
            while inside(next), filled(next) {
                current = next
                next = after(current)
            }
        } else {
            current = next
            while !filled(current), inside(after(current)) { current = after(current) }
        }
        return current
    }
}
