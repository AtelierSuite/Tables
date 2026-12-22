import Foundation
import TablesEngine

/// Data validation rules and outline groups.
extension Bridge {
    func performData(_ command: String, _ r: [String: Any]) throws -> Any? {
        switch command {
        case "validationInfo":
            return validationInfo()
        case "validationItems":
            return ["items": session.dropDownItems ?? []]
        case "setValidation":
            let rule = validation(from: r)
            if session.document.isNumbers && !rule.supportsNumbersMenu { throw NumbersEditPolicy.Violation.structure }
            session.setDataValidation(rule)
        case "clearValidation":
            session.setDataValidation(nil)
        case "enter":
            session.commit(r["text"] as? String ?? "", at: session.selectedAddress, then: nil)
        case "toggleOutline":
            guard let line = r["summary"] as? Int, let level = r["level"] as? Int else { break }
            session.toggleOutlineGroup(summary: line, level: level, axis: axis(r))
        case "foldOutline":
            session.foldOutline(collapsing: r["collapse"] as? Bool ?? true, axis: axis(r))
        default:
            return try performRules(command, r)
        }
        return nil
    }

    private func axis(_ r: [String: Any]) -> OutlineAxis {
        r["axis"] as? String == "column" ? .column : .row
    }

    private func validationInfo() -> [String: Any] {
        var info: [String: Any] = ["allowed": session.allowsDataValidation, "listsOnly": session.document.isNumbers]
        guard let rule = session.selectedDataValidation else { return info }
        info["rule"] = [
            "kind": rule.kind.rawValue, "comparison": rule.comparison.rawValue,
            "value1": DataValidation.input(for: rule.formula1), "value2": DataValidation.input(for: rule.formula2),
            "allowsBlank": rule.allowsBlank, "showsDropDown": rule.showsDropDown,
            "showsInput": rule.showsInputMessage, "promptTitle": rule.promptTitle ?? "", "promptMessage": rule.promptMessage ?? "",
            "showsError": rule.showsErrorMessage, "style": rule.alertStyle.rawValue,
            "errorTitle": rule.errorTitle ?? "", "errorMessage": rule.errorMessage ?? "",
        ] as [String: Any]
        return info
    }

    private func validation(from r: [String: Any]) -> DataValidation {
        let kind = DataValidation.Kind(rawValue: r["kind"] as? String ?? "") ?? .any
        func text(_ key: String) -> String? {
            let value = r[key] as? String ?? ""
            return value.isEmpty ? nil : value
        }
        return DataValidation(
            ranges: [], kind: kind,
            comparison: DataValidation.Comparison(rawValue: r["comparison"] as? String ?? "") ?? .between,
            formula1: DataValidation.formula(fromInput: r["value1"] as? String ?? "", kind: kind),
            formula2: DataValidation.formula(fromInput: r["value2"] as? String ?? "", kind: kind),
            allowsBlank: r["allowsBlank"] as? Bool ?? true, showsDropDown: r["showsDropDown"] as? Bool ?? true,
            showsInputMessage: r["showsInput"] as? Bool ?? true, showsErrorMessage: r["showsError"] as? Bool ?? true,
            alertStyle: DataValidation.AlertStyle(rawValue: r["style"] as? String ?? "") ?? .stop,
            errorTitle: text("errorTitle"), errorMessage: text("errorMessage"),
            promptTitle: text("promptTitle"), promptMessage: text("promptMessage"))
    }

    func outlineLayout(of sheet: Worksheet, axis: OutlineAxis) -> [[String: Any]] {
        sheet.outline(axis).groups().map { group in
            [
                "start": group.lines.lowerBound, "end": group.lines.upperBound, "level": group.level,
                "summary": group.summary, "collapsed": sheet.isCollapsed(group, axis: axis),
            ]
        }
    }
}

extension WebSession {
    var allowsConditionalRules: Bool { !document.isPlainText && !document.isNumbers }
    var allowsDataValidation: Bool {
        allowsConditionalRules || document.numbersEditingSource?.allowsMenus(in: activeSheet.id) == true
    }

    var selectedDataValidation: DataValidation? {
        guard allowsDataValidation else { return nil }
        return activeSheet.dataValidation(at: selectedAddress)
    }

    /// The list rule whose arrow the selected cell shows.
    var dropDownRule: DataValidation? {
        guard !hasMultipleSelections, let rule = selectedDataValidation, rule.kind == .list, rule.showsDropDown else { return nil }
        let sheet = activeSheet
        guard sheet.expandedToMerges(CellRange(selectedAddress)) == sheet.expandedToMerges(selection) else { return nil }
        return rule
    }

    var dropDownItems: [String]? {
        guard let rule = dropDownRule else { return nil }
        return workbook.dataValidationItems(for: rule, at: selectedAddress, sheetIndex: activeIndex)
    }

    func setDataValidation(_ rule: DataValidation?) {
        guard allowsDataValidation else { return }
        let index = activeIndex
        let sheet = workbook.sheets[index]
        let ranges = selectedRanges.map { sheet.expandedToMerges($0) }
        var placed = rule
        placed?.ranges = ranges.map(\.normalized)
        change { workbook.sheets[index].setDataValidation(placed, for: ranges) }
    }

    func toggleOutlineGroup(summary: Int, level: Int, axis: OutlineAxis) {
        let index = activeIndex
        guard let group = workbook.sheets[index].outline(axis).groups().first(where: { $0.summary == summary && $0.level == level }) else { return }
        change(layout: true) {
            if workbook.sheets[index].isCollapsed(group, axis: axis) {
                workbook.sheets[index].expand(group, axis: axis)
            } else {
                workbook.sheets[index].collapse(group, axis: axis)
            }
        }
        clampSelection()
    }

    /// Folds or opens every group the selection touches.
    func foldOutline(collapsing: Bool, axis: OutlineAxis) {
        let index = activeIndex
        let box = selection.normalized
        let lines = axis == .row ? box.start.row...box.end.row : box.start.column...box.end.column
        let groups = workbook.sheets[index].outline(axis).groups().filter {
            $0.lines.overlaps(lines) || lines.contains($0.summary)
        }
        guard !groups.isEmpty else { return }
        change(layout: true) {
            for group in collapsing ? groups.reversed() : groups {
                if collapsing {
                    workbook.sheets[index].collapse(group, axis: axis)
                } else {
                    workbook.sheets[index].expand(group, axis: axis)
                }
            }
        }
        clampSelection()
    }
}
