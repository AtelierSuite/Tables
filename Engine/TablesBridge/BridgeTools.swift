import Foundation
import TablesEngine

/// The requests behind the menus beyond plain editing: view options, sorting
/// and filtering, find, links, comments, names, protection and the like.
/// Each calls the same engine functions the Apple apps' session does.
extension Bridge {
    func performTool(_ command: String, _ r: [String: Any]) throws -> Any? {
        switch command {
        // View
        case "viewOption":
            guard let option = r["option"] as? String, let isOn = r["on"] as? Bool else { break }
            session.setViewOption(option, to: isOn)

        // Sorting and filtering
        case "sort":
            session.sortSelection(ascending: r["ascending"] as? Bool ?? true)
        case "sortInfo":
            return sortInfo()
        case "sortRange":
            let keys = (r["keys"] as? [[String: Any]] ?? []).compactMap { key -> SortKey? in
                guard let column = key["column"] as? Int else { return nil }
                return SortKey(column: column, isAscending: key["ascending"] as? Bool ?? true)
            }
            guard !keys.isEmpty else { break }
            let start = try address(r, "row", "column"), end = try address(r, "endRow", "endColumn")
            session.sort(CellRange(start: start, end: end), by: keys, hasHeader: r["hasHeader"] as? Bool ?? false)
        case "toggleFilter":
            session.toggleAutoFilter()
        case "clearFilters":
            session.clearFilters()
        case "filterInfo":
            return filterInfo(column: r["column"] as? Int)
        case "setFilter":
            guard let column = r["column"] as? Int else { break }
            var criterion = criterion(from: r)
            if case .values(var chosen, let blanks, _)? = criterion {
                let sheet = session.activeSheet
                let values = sheet.filterValues(forColumn: column, at: session.selectedAddress).values
                let remaining = values.dropFirst(2000)
                if case .values(let existing, _, _)? = sheet.filterCriterion(forColumn: column, at: session.selectedAddress) {
                    chosen.formUnion(remaining.filter { existing.contains($0) })
                } else {
                    chosen.formUnion(remaining)
                }
                criterion = .values(chosen, includesBlanks: blanks)
            }
            if let second = r["second"] as? [String: Any] {
                guard case .conditions(let left, nil, _) = criterion,
                      case .conditions(let right, nil, _) = self.criterion(from: second),
                      let both = r["matchesBoth"] as? Bool else { break }
                criterion = .conditions(left, right, matchesBoth: both)
            }
            session.setFilter(criterion, forColumn: column)

        // Find
        case "find":
            return find(r)
        case "replace":
            return replace(r)

        // Links
        case "linkInfo":
            return linkInfo()
        case "setLink":
            guard session.setHyperlink(r["target"] as? String ?? "", display: r["display"] as? String ?? "") else {
                throw Failure(message: String(localized: "Hyperlink.CannotOpen", bundle: nil))
            }
        case "removeLinks":
            session.removeHyperlinks()
        case "followLink":
            return try followLink()

        // Comments
        case "commentInfo":
            return commentInfo()
        case "addComment":
            session.addComment(r["text"] as? String ?? "", isNote: r["note"] as? Bool ?? true, author: author(r))
        case "replyComment":
            session.reply(r["text"] as? String ?? "", author: author(r))
        case "updateNote":
            session.updateNote(r["text"] as? String ?? "")
        case "resolveComment":
            session.setResolved(r["resolved"] as? Bool ?? true)
        case "deleteComments":
            session.deleteComments()

        // Names
        case "names":
            return names()
        case "addName":
            try nameEdit { try $0.addDefinedName(r["name"] as? String ?? "", refersTo: r["formula"] as? String ?? "", scope: scope(r)) }
        case "updateName":
            let name = r["name"] as? String ?? "", scope = scope(r)
            try nameEdit { workbook in
                if let formula = r["formula"] as? String { try workbook.setDefinedNameFormula(name, scope: scope, to: formula) }
                if let newName = r["newName"] as? String, newName != name {
                    try workbook.renameDefinedName(name, scope: scope, to: newName)
                }
            }
        case "removeName":
            try nameEdit { try $0.removeDefinedName(r["name"] as? String ?? "", scope: scope(r)) }
        case "goTo":
            guard session.go(to: r["text"] as? String ?? "") else { throw Failure(message: "") }

        // Outlines
        case "group", "ungroup":
            session.setGrouped(command == "group", axis: r["axis"] as? String == "column" ? .column : .row)

        // Protection
        case "protectionInfo":
            return protectionInfo()
        case "protect":
            let allowed = Set((r["allow"] as? [String] ?? []).compactMap(SheetProtection.Action.init(rawValue:)))
            session.protect(workbook: r["target"] as? String == "workbook", password: r["password"] as? String ?? "",
                            allowing: SheetProtection.defaultAllowed.union(allowed))
        case "unprotect":
            guard session.unprotect(workbook: r["target"] as? String == "workbook", password: r["password"] as? String ?? "") else {
                throw Failure(message: String(localized: "Protection.WrongPassword", bundle: nil))
            }

        // The document
        case "properties":
            return properties()
        case "setProperties":
            session.setProperties(r)
        case "refreshPivots":
            try session.refreshPivotTables()
        case "pivotBegin", "pivotApply", "pivotRefresh":
            return try performPivot(command, r)

        default:
            return try performData(command, r)
        }
        return nil
    }

    // MARK: - Arguments

    private func author(_ r: [String: Any]) -> String {
        let name = (r["author"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? String(localized: "Comment.Author.Unknown", bundle: nil) : name
    }

    private func scope(_ r: [String: Any]) -> Worksheet.ID? {
        (r["scope"] as? String).flatMap(UUID.init(uuidString:))
    }

    private func nameEdit(_ body: (inout Workbook) throws -> Void) throws {
        var failure: Error?
        session.change {
            var workbook = session.workbook
            do {
                try body(&workbook)
                workbook.recalculate()
                session.workbook = workbook
            } catch {
                failure = error
            }
        }
        if let failure { throw Failure(message: (failure as? DefinedNameError)?.message ?? failure.localizedDescription) }
    }

    private func criterion(from r: [String: Any]) -> AutoFilter.Criterion? {
        if let values = r["values"] as? [String] {
            return .values(Set(values), includesBlanks: r["blanks"] as? Bool ?? false)
        }
        guard let kind = r["condition"] as? String else { return nil }
        if let dynamic = DynamicFilter(rawValue: kind) { return .dynamic(dynamic) }
        let value = (r["value"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        func escaped(_ text: String) -> String {
            text.reduce(into: "") { result, character in
                if "*?~".contains(character) { result.append("~") }
                result.append(character)
            }
        }
        switch kind {
        case "equals": return .conditions(.init(.equal, value))
        case "doesNotEqual": return .conditions(.init(.notEqual, value))
        case "greaterThan": return .conditions(.init(.greaterThan, value))
        case "greaterThanOrEqual": return .conditions(.init(.greaterThanOrEqual, value))
        case "lessThan": return .conditions(.init(.lessThan, value))
        case "lessThanOrEqual": return .conditions(.init(.lessThanOrEqual, value))
        case "contains": return .conditions(.init(.equal, "*" + escaped(value) + "*"))
        case "doesNotContain": return .conditions(.init(.notEqual, "*" + escaped(value) + "*"))
        case "beginsWith": return .conditions(.init(.equal, escaped(value) + "*"))
        case "endsWith": return .conditions(.init(.equal, "*" + escaped(value)))
        case "top", "bottom":
            guard let count = Double(value), count >= 1 else { return nil }
            return .top(count: count.rounded(.down), isBottom: kind == "bottom")
        default: return nil
        }
    }

    private func findOptions(_ r: [String: Any]) -> FindOptions {
        FindOptions(matchesCase: r["matchCase"] as? Bool ?? false, matchesWholeCell: r["wholeCell"] as? Bool ?? false,
                    lookIn: (r["lookIn"] as? String).flatMap(FindOptions.LookIn.init(rawValue:)) ?? .formulasAndValues)
    }

    // MARK: - Responses

    private func sortInfo() -> [String: Any] {
        let (range, hasHeader) = session.dataRange
        let sheet = session.activeSheet
        let box = range.normalized
        return [
            "range": self.range(box), "name": box.a1, "hasHeader": hasHeader,
            "column": min(max(session.selectedAddress.column, box.start.column), box.end.column),
            "columns": (box.start.column...box.end.column).map { column -> [String: Any] in
                let header = CellFormatter.displayText(for: sheet[CellAddress(row: box.start.row, column: column)])
                return ["column": column, "letter": CellAddress.columnName(column), "header": header]
            },
        ]
    }

    /// The sheet's filter, for the buttons along its header row.
    func filterLayout(_ filter: AutoFilter) -> [String: Any] {
        let box = filter.range.normalized
        return [
            "range": range(box),
            "buttons": (box.start.column...box.end.column).filter {
                !filter.hiddenButtons.contains($0 - box.start.column)
            },
            "active": filter.columns.keys.map { filter.sheetColumn($0) }.sorted(),
        ] as [String: Any]
    }

    private func filterInfo(column wanted: Int?) -> Any {
        let sheet = session.activeSheet
        guard let filter = sheet.filter(at: session.selectedAddress) else { return NSNull() }
        let box = filter.range.normalized
        let column = min(max(wanted ?? session.selectedAddress.column, box.start.column), box.end.column)
        let (values, hasBlanks) = sheet.filterValues(forColumn: column, at: session.selectedAddress)
        var info: [String: Any] = [
            "valuesOnly": session.document.isNumbers,
            "range": range(box), "column": column, "letter": CellAddress.columnName(column),
            "values": Array(values.prefix(2000)), "more": max(values.count - 2000, 0), "hasBlanks": hasBlanks,
        ]
        switch sheet.filterCriterion(forColumn: column, at: session.selectedAddress) {
        case .values(let shown, let includesBlanks, _)?:
            info["shown"] = shown.sorted()
            info["blanks"] = includesBlanks
        case .conditions(let condition, let second, let both)?:
            info["condition"] = ["comparison": condition.comparison.rawValue, "value": condition.value]
            if let second {
                info["second"] = ["comparison": second.comparison.rawValue, "value": second.value]
                info["matchesBoth"] = both
            }
        case .top(let count, false, let isBottom)?:
            info["condition"] = ["comparison": isBottom ? "bottom" : "top", "value": CellValue.plainNumberString(count)]
        case .dynamic(let kind)?:
            info["condition"] = ["comparison": kind.rawValue, "value": ""]
        case .some:
            info["kept"] = true
        case nil:
            break
        }
        return info
    }

    private func find(_ r: [String: Any]) -> [String: Any] {
        let matches = session.workbook.matches(for: r["query"] as? String ?? "", options: findOptions(r))
        return [
            "count": matches.count,
            "matches": matches.prefix(500).map { match -> [String: Any] in
                [
                    "sheet": match.sheetID.uuidString, "sheetName": session.workbook[match.sheetID]?.name ?? "",
                    "row": match.address.row, "column": match.address.column, "name": match.address.a1, "text": match.text,
                ]
            },
        ]
    }

    private func replace(_ r: [String: Any]) -> [String: Any] {
        let query = r["query"] as? String ?? "", replacement = r["replacement"] as? String ?? ""
        let options = findOptions(r)
        var result = ReplaceResult()
        session.change {
            if r["all"] as? Bool == true {
                result = session.workbook.replaceAll(query, with: replacement, options: options)
            } else if let id = sheetID(r, "sheet"), let address = try? self.address(r) {
                let matches = session.workbook.matches(for: query, options: options).filter { $0.sheetID == id && $0.address == address }
                result = session.workbook.replace(matches, query: query, with: replacement, options: options)
            }
            if !result.replaced.isEmpty { session.workbook.recalculate() }
        }
        return [
            "replaced": result.replaced.count,
            "invalidFormula": result.skippedCount(.invalidFormula),
            "formulaResult": result.skippedCount(.formulaResult),
            "notANumber": result.skippedCount(.notANumber),
        ]
    }

    private func linkInfo() -> [String: Any] {
        let sheet = session.activeSheet
        let address = session.selectedAddress
        let cell = sheet[address]
        return [
            "target": sheet.hyperlinks[address]?.target ?? "",
            "exists": sheet.hyperlinks[address] != nil,
            "display": cell.formula == nil ? CellFormatter.displayText(for: cell) : "",
        ]
    }

    private func followLink() throws -> Any? {
        let sheet = session.activeSheet
        guard let link = session.workbook.hyperlink(at: session.selectedAddress, onSheet: sheet.id),
              let destination = session.workbook.destination(of: link, from: sheet.id) else {
            throw Failure(message: String(localized: "Hyperlink.CannotOpen", bundle: nil))
        }
        switch destination {
        case .external(let address):
            return ["url": address.trimmingCharacters(in: .whitespaces)]
        case .cells(let id, let range):
            session.reveal(range, onSheet: id)
            return nil
        }
    }

    private func commentInfo() -> Any {
        guard let comment = session.activeSheet.comments[session.selectedAddress] else { return NSNull() }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return [
            "note": comment.kind == .note, "resolved": comment.isResolved,
            "entries": comment.entries.map { entry -> [String: Any] in
                ["author": entry.author, "text": entry.text, "date": entry.date.map(formatter.string(from:)) ?? ""]
            },
        ] as [String: Any]
    }

    private func names() -> [String: Any] {
        let workbook = session.workbook
        let sheet = session.activeSheet
        return [
            "names": workbook.editableDefinedNames.map { name -> [String: Any] in
                [
                    "name": name.name, "formula": "=" + name.formula,
                    "scope": name.scope?.uuidString ?? NSNull(),
                    "scopeLabel": name.scope.map { workbook[$0]?.name ?? "" } ?? String(localized: "Names.Scope.Workbook", bundle: nil),
                    "canGo": workbook.target(of: name, from: sheet.id) != nil,
                ]
            },
            "suggestedName": workbook.suggestedDefinedName(for: session.selection, on: sheet.id),
            "selectionFormula": "=" + DefinedName.formula(for: session.selection, onSheetNamed: sheet.name),
            "sheet": sheet.id.uuidString, "sheetName": sheet.name,
        ]
    }

    private func protectionInfo() -> [String: Any] {
        let workbook = session.workbook
        let sheet = session.activeSheet
        let offered: [(SheetProtection.Action, String)] = [
            (.formatCells, "Protection.Allow.FormatCells"), (.formatColumns, "Protection.Allow.FormatColumns"),
            (.formatRows, "Protection.Allow.FormatRows"), (.insertColumns, "Protection.Allow.InsertColumns"),
            (.insertRows, "Protection.Allow.InsertRows"), (.deleteColumns, "Protection.Allow.DeleteColumns"),
            (.deleteRows, "Protection.Allow.DeleteRows"), (.objects, "Protection.Allow.Objects"),
        ]
        return [
            "sheet": sheet.isProtected, "sheetPassword": sheet.protection?.password.isSet == true,
            "workbook": workbook.isStructureLocked, "workbookPassword": workbook.protection?.password.isSet == true,
            "actions": offered.map { ["id": $0.0.rawValue, "key": $0.1] },
        ]
    }

    private func properties() -> [String: Any] {
        let properties = session.workbook.documentProperties
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return [
            "title": properties.title, "author": properties.author, "subject": properties.subject,
            "keywords": properties.keywords, "category": properties.category, "comments": properties.comments,
            "lastModifiedBy": properties.lastModifiedBy, "application": properties.application, "company": properties.company,
            "created": properties.created.map(formatter.string(from:)) ?? "",
            "modified": properties.modified.map(formatter.string(from:)) ?? "",
        ]
    }
}

extension WebSession {
    // MARK: - View options

    func setViewOption(_ option: String, to isOn: Bool) {
        guard !document.isPlainText && !document.isNumbers else { return }
        let path: WritableKeyPath<Worksheet, Bool>
        switch option {
        case "gridLines": path = \.showsGridLines
        case "headings": path = \.showsHeadings
        case "zeros": path = \.showsZeros
        case "formulas": path = \.showsFormulas
        default: return
        }
        let index = activeIndex
        change(layout: true) { workbook.sheets[index][keyPath: path] = isOn }
    }

    // MARK: - Sorting and filtering

    var allowsFiltering: Bool {
        !formatting.isEmpty && (!document.isNumbers || document.numbersEditingSource?.tables[activeSheet.id]?.allowsQuickFilters == true)
    }

    var dataRange: (range: CellRange, hasHeader: Bool) {
        workbook.dataRange(for: selection, onSheetAt: activeIndex)
    }

    func sort(_ range: CellRange, by keys: [SortKey], hasHeader: Bool) {
        let index = activeIndex
        change(layout: true) {
            do {
                try workbook.sheets[index].sortRows(in: range, by: keys, hasHeader: hasHeader)
                workbook.recalculate()
            } catch {
                switch error as? SortFailure {
                case .arrayFormula?: message = String(localized: "Sort.Failed.ArrayFormula", bundle: nil)
                default: message = String(localized: "Sort.Failed.MergedCells", bundle: nil)
                }
            }
        }
    }

    /// Fills the blanks of the selected cell's column after its examples. False when they show no pattern.
    func flashFill() -> Bool {
        let (range, hasHeader) = dataRange
        let index = activeIndex
        let column = selectedAddress.column
        guard range.normalized.columnRange.contains(column) else { return false }
        var sheet = workbook.sheets[index]
        guard let filled = sheet.flashFill(column: column, in: range, hasHeader: hasHeader), filled > 0 else { return false }
        change {
            workbook.sheets[index] = sheet
            workbook.recalculate()
        }
        return true
    }

    func sortSelection(ascending: Bool) {
        let (range, hasHeader) = dataRange
        let column = min(max(selectedAddress.column, range.start.column), range.end.column)
        sort(range, by: [SortKey(column: column, isAscending: ascending)], hasHeader: hasHeader)
    }

    func toggleAutoFilter() {
        guard allowsFiltering else { return }
        let index = activeIndex
        let range = dataRange.range
        if let table = document.numbersEditingSource?.tables[activeSheet.id] {
            filterEdit { table.toggleQuickFilter(in: &$0.sheets[index]) }
        } else {
            filterEdit { $0.sheets[index].toggleFilter(in: range) }
        }
    }

    func setFilter(_ criterion: AutoFilter.Criterion?, forColumn column: Int) {
        let index = activeIndex
        let address = selectedAddress
        filterEdit { $0.sheets[index].setFilter(criterion, forColumn: column, at: address) }
    }

    func clearFilters() {
        let index = activeIndex
        let address = selectedAddress
        filterEdit { $0.sheets[index].clearFilterCriteria(at: address) }
    }

    private func filterEdit(_ body: (inout Workbook) -> Void) {
        change(layout: true) {
            body(&workbook)
            workbook.recalculate()
        }
        clampSelection()
    }

    // MARK: - Links

    @discardableResult
    func setHyperlink(_ target: String, display: String) -> Bool {
        let index = activeIndex
        let address = selectedAddress
        guard var link = CellHyperlink.parse(target, in: workbook, from: workbook.sheets[index].id) else { return false }
        let existing = workbook.sheets[index].hyperlinks[address]
        link.tooltip = existing?.tooltip
        var cell = workbook.sheets[index][address]
        let text = display.trimmingCharacters(in: .whitespacesAndNewlines)
        if cell.formula == nil {
            if !text.isEmpty {
                if CellFormatter.displayText(for: cell) != text { cell.value = .text(text) }
            } else if cell.value == .empty {
                cell.value = .text(link.target)
            }
        }
        link.display = cell.formula == nil && !text.isEmpty ? text : nil
        if existing == nil, formatting.contains(.styles) {
            cell.style.textColorHex = CellHyperlink.textColorHex
            cell.style.isUnderlined = true
        }
        change {
            workbook.sheets[index][address] = cell
            workbook.sheets[index].hyperlinks[address] = link
            workbook.recalculate()
        }
        return true
    }

    func removeHyperlinks() {
        let index = activeIndex
        let ranges = selectedRanges.map(\.normalized)
        change {
            let removed = workbook.sheets[index].hyperlinks.keys.filter { address in ranges.contains { $0.contains(address) } }
            for address in removed {
                workbook.sheets[index].hyperlinks[address] = nil
                var cell = workbook.sheets[index][address]
                guard let color = cell.style.textColorHex?.uppercased(),
                      color == CellHyperlink.textColorHex || color == "FF" + CellHyperlink.textColorHex,
                      cell.style.isUnderlined else { continue }
                cell.style.textColorHex = nil
                cell.style.isUnderlined = false
                workbook.sheets[index][address] = cell
            }
        }
    }

    /// Brings a sheet up and selects a range of it.
    func reveal(_ range: CellRange, onSheet id: Worksheet.ID) {
        guard let sheet = workbook[id] else { return }
        if activeSheetID != id { selectSheet(id) }
        let box = range.normalized
        guard sheet.contains(box.start) else { return }
        let end = CellAddress(row: min(box.end.row, sheet.rowCount - 1), column: min(box.end.column, sheet.columnCount - 1))
        anchor = box.start
        selection = sheet.expandedToMerges(CellRange(start: box.start, end: end))
        additionalSelections = []
    }

    /// Goes to what was typed in the name box: a name, or a place such as `B2:C4` or `Sheet2!A1`.
    func go(to text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let sheet = activeSheet
        if let name = workbook.definedName(named: trimmed, scope: sheet.id) ?? workbook.definedName(named: trimmed, scope: nil),
           let target = workbook.target(of: name, from: sheet.id),
           workbook[target.sheetID]?.contains(target.range.normalized.start) == true {
            reveal(target.range, onSheet: target.sheetID)
            return true
        }
        guard let place = workbook.destination(ofLocation: trimmed, from: sheet.id),
              workbook[place.sheet]?.contains(place.range.normalized.start) == true else { return false }
        reveal(place.range, onSheet: place.sheet)
        return true
    }

    // MARK: - Comments

    func addComment(_ text: String, isNote: Bool, author: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowsComments, !isNote || !document.isNumbers, !body.isEmpty else { return }
        let index = activeIndex
        let address = selectedAddress
        change {
            workbook.sheets[index].comments[address] = isNote ? .note(author: author, text: body) : .thread(author: author, text: body)
        }
    }

    func reply(_ text: String, author: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = activeIndex
        let address = selectedAddress
        guard !body.isEmpty, workbook.sheets[index].comments[address]?.kind == .thread else { return }
        change {
            workbook.sheets[index].comments[address]?.entries.append(CellComment.Entry(author: author, text: body, date: Date()))
        }
    }

    func updateNote(_ text: String) {
        let index = activeIndex
        let address = selectedAddress
        guard workbook.sheets[index].comments[address]?.kind == .note else { return }
        change { workbook.sheets[index].comments[address]?.entries[0].text = text }
    }

    func setResolved(_ resolved: Bool) {
        let index = activeIndex
        let address = selectedAddress
        change { workbook.sheets[index].comments[address]?.isResolved = resolved }
    }

    func deleteComments() {
        let index = activeIndex
        let ranges = selectedRanges.map(\.normalized)
        change {
            workbook.sheets[index].comments = workbook.sheets[index].comments.filter { address, _ in
                !ranges.contains { $0.contains(address) }
            }
        }
    }

    // MARK: - Outlines

    func setGrouped(_ grouped: Bool, axis: OutlineAxis) {
        let index = activeIndex
        let box = selection.normalized
        let lines = axis == .row ? box.start.row...box.end.row : box.start.column...box.end.column
        change(layout: true) {
            if grouped {
                workbook.sheets[index].group(lines, axis: axis)
            } else {
                workbook.sheets[index].ungroup(lines, axis: axis)
            }
        }
    }

    // MARK: - Protection

    func protect(workbook wholeWorkbook: Bool, password: String, allowing allowed: Set<SheetProtection.Action>) {
        let index = activeIndex
        change {
            if wholeWorkbook {
                workbook.protect(password: password)
            } else {
                workbook.sheets[index].protect(password: password, allowing: allowed)
            }
        }
    }

    func unprotect(workbook wholeWorkbook: Bool, password: String) -> Bool {
        let index = activeIndex
        var unlocked = false
        change {
            unlocked = wholeWorkbook ? workbook.unprotect(password: password) : workbook.sheets[index].unprotect(password: password)
        }
        return unlocked
    }

    // MARK: - The document

    func setProperties(_ r: [String: Any]) {
        change {
            func set(_ key: String, _ path: WritableKeyPath<DocumentProperties, String>) {
                if let value = r[key] as? String { workbook.documentProperties[keyPath: path] = value }
            }
            set("title", \.title)
            set("author", \.author)
            set("subject", \.subject)
            set("keywords", \.keywords)
            set("category", \.category)
            set("comments", \.comments)
        }
    }

    func refreshPivotTables() throws {
        var failure: Error?
        change(layout: true) {
            do {
                try workbook.refreshAllPivotTables()
                workbook.recalculate()
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }
}
