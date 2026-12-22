import Foundation

extension DataValidation {
    public var supportsNumbersMenu: Bool { NumbersMenu(self) != nil }
}

struct NumbersMenu: Hashable {
    static let modelType = 6206
    let items: [String]

    init?(_ rule: DataValidation) {
        guard let items = rule.literalItems, !items.isEmpty, items.count <= 250,
              rule == DataValidation(ranges: rule.ranges, kind: .list, formula1: DataValidation.listFormula(items: items)),
              Set(items).count == items.count, items.allSatisfy({ Self.value($0) != nil }) else { return nil }
        self.items = items
    }

    private static func value(_ label: String) -> CellValue? {
        let cell = CellInputParser.cell(from: label, inheriting: .default)
        guard cell.formula == nil, CellFormatter.displayText(for: cell) == label else { return nil }
        switch cell.value {
        case .text(let text) where text == label: return cell.value
        case .number(let number) where number.isFinite && Double(label) == number: return cell.value
        default: return nil
        }
    }

    static func rule(_ entry: ProtobufMessage, archive: IWAArchive) -> DataValidation? {
        guard let spec = entry.message(12), spec.int(1) == 7,
              let id = spec.message(6)?.uint(1), let model = archive[id], model.type == modelType,
              !archive.patchedObjects.contains(id), !model.message.has(1) else { return nil }
        let values = model.message.messages(2)
        guard values.first?.int(1) == 1 else { return nil }
        var items: [String] = []
        for item in values.dropFirst() {
            let label: String
            switch item.int(1) {
            case 5:
                guard let text = item.message(5)?.string(1), value(text) == .text(text) else { return nil }
                label = text
            case 4:
                guard let number = item.message(4), number.uint(2) == 0, !number.has(5),
                      let n = number.double(1), n.isFinite else { return nil }
                label = CellFormatter.displayText(for: Cell(value: .number(n)))
                guard value(label) == .number(n) else { return nil }
            default: return nil
            }
            items.append(label)
        }
        let rule = DataValidation(ranges: [], kind: .list, formula1: DataValidation.listFormula(items: items))
        return NumbersMenu(rule)?.items == items ? rule : nil
    }

    var model: ProtobufMessage {
        var blank = ProtobufMessage(), model = ProtobufMessage()
        blank.set(1, uint: 1)
        let values = items.map { label in
            var item = ProtobufMessage(), payload = ProtobufMessage(), format = ProtobufMessage()
            if case .number(let number) = Self.value(label) {
                item.set(1, uint: 4)
                payload.set(1, [.fixed64(number.bitPattern)])
                payload.set(2, uint: 0)
                format.set(1, uint: 256)
                payload.set(3, message: format)
                payload.set(6, bool: false)
                let bytes = NumbersCellStorage.decimal128(number)
                payload.set(7, uint: bytes.prefix(8).reversed().reduce(0) { $0 << 8 | UInt64($1) })
                payload.set(8, uint: bytes.suffix(8).reversed().reduce(0) { $0 << 8 | UInt64($1) })
                item.set(4, message: payload)
            } else {
                item.set(1, uint: 5)
                payload.set(1, bytes: Array(label.utf8))
                format.set(1, uint: 260)
                payload.set(2, message: format)
                for field in 4...6 { payload.set(field, bool: false) }
                item.set(5, message: payload)
            }
            return item
        }
        model.set(2, messages: [blank] + values)
        return model
    }

    static func cells(in sheet: Worksheet) throws -> [CellAddress: NumbersMenu] {
        var result: [CellAddress: NumbersMenu] = [:]
        for rule in sheet.dataValidations {
            guard let menu = NumbersMenu(rule) else { throw NumbersEditPolicy.Violation.structure }
            for range in rule.ranges {
                guard sheet.contains(range.start), sheet.contains(range.end),
                      range.rowRange.count <= (100_000 - result.count) / range.columnRange.count
                else { throw NumbersEditPolicy.Violation.structure }
                for address in range.addresses {
                    guard result.updateValue(menu, forKey: address) == nil else { throw NumbersEditPolicy.Violation.structure }
                }
            }
        }
        return result
    }
}

extension NumbersSource {
    public func allowsMenus(in id: Worksheet.ID) -> Bool {
        guard let table = tables[id], !table.isPivot, !table.hasUnmergedChanges,
              let listID = archive[table.modelIdentifier]?.message.message(4)?.message(21)?.uint(1),
              let list = archive[listID]?.message, list.int(1) == 12, !list.has(4),
              !archive.patchedObjects.contains(listID) else { return false }
        return true
    }
}
