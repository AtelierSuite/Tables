import Foundation

enum NumbersComments {
    static let field: UInt32 = 0x80000
    static let authorStorage = 213
    static let author = 212
    static let comment = 3056

    static func read(_ entry: ProtobufMessage, archive: IWAArchive) -> CellComment? {
        guard let id = entry.message(10)?.uint(1), let root = archive[id] else { return nil }
        var entries: [CellComment.Entry] = []
        var seen: Set<UInt64> = []
        let replies = root.message.messages(4)
        let ids = [id] + replies.compactMap { $0.uint(1) }
        guard ids.count == replies.count + 1 else { return nil }
        for identifier in ids {
            guard seen.insert(identifier).inserted, let object = archive[identifier], object.type == comment,
                  let text = object.message.string(1), identifier == id || !object.message.has(4) else { return nil }
            let message = object.message
            let name = archive[message.message(3)]?.message.string(1) ?? ""
            let seconds = message.message(2)?.double(1)
            let date = seconds.flatMap { $0.isFinite ? Date(timeIntervalSinceReferenceDate: $0) : nil }
            let uuid = MergeOwners.UUID(message.message(5)) ?? MergeOwners.UUID(lower: identifier, upper: 0)
            entries.append(CellComment.Entry(id: string(uuid), author: name, text: text, date: date))
        }
        return CellComment(kind: .thread, entries: entries)
    }

    private static func string(_ uuid: MergeOwners.UUID) -> String {
        let hex = String(format: "%016llX%016llX", uuid.upper, uuid.lower)
        let groups = [8, 4, 4, 4, 12]
        var rest = hex[...]
        return "{" + groups.map { count in
            defer { rest = rest.dropFirst(count) }
            return String(rest.prefix(count))
        }.joined(separator: "-") + "}"
    }

    static func uuid(_ id: String) -> ProtobufMessage {
        let hex = id.filter(\.isHexDigit)
        let value = hex.count == 32 ? hex : UUID().uuidString.filter(\.isHexDigit)
        var message = ProtobufMessage()
        message.set(1, uint: UInt64(value.suffix(16), radix: 16) ?? 0)
        message.set(2, uint: UInt64(value.prefix(16), radix: 16) ?? 0)
        return message
    }

    static func reference(_ identifier: UInt64) -> ProtobufMessage {
        var ref = ProtobufMessage()
        ref.set(1, uint: identifier)
        return ref
    }
}

extension NumbersSource {
    public func allowsComments(in id: Worksheet.ID) -> Bool {
        guard let table = tables[id], !table.isPivot, !table.hasUnmergedChanges,
              let listID = archive[table.modelIdentifier]?.message.message(4)?.message(19)?.uint(1),
              let list = archive[listID]?.message, list.int(1) == 10, !list.has(4),
              !archive.patchedObjects.contains(listID),
              let authors = archive.identifiers(ofType: NumbersComments.authorStorage).first,
              !archive.patchedObjects.contains(authors) else { return false }
        let items = list.messages(3)
        guard let sheet = imported[id], items.count == sheet.comments.count else { return false }
        var keys = Set<UInt64>()
        var objects = Set<UInt64>()
        for item in items {
            guard let key = item.uint(1), key < UInt64(UInt32.max), keys.insert(key).inserted,
                  let root = item.message(10)?.uint(1), objects.insert(root).inserted, let object = archive[root],
                  !archive.patchedObjects.contains(root), item.uint(2) == 1,
                  object.path == archive[listID]?.path else { return false }
            for reply in object.message.messages(4) {
                guard let identifier = reply.uint(1), objects.insert(identifier).inserted,
                      !archive.patchedObjects.contains(identifier),
                      archive[identifier]?.path == object.path else { return false }
            }
        }
        for address in sheet.comments.keys {
            guard let bytes = table.storage[address], let key = NumbersCellStorage(bytes)?.key(of: NumbersComments.field),
                  keys.remove(key) != nil else { return false }
        }
        return keys.isEmpty
    }
}
