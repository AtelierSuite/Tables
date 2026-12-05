import Foundation
import TablesEngine

/// Conditional formats: listing a sheet's rules, adding one from a preset, reordering and removing.
extension Bridge {
    func performRules(_ command: String, _ r: [String: Any]) throws -> Any? {
        switch command {
        case "rules":
            return rulesInfo()
        case "addRule":
            guard let rule = rule(from: r) else { break }
            session.editRules { $0.insert(rule, at: 0) }
        case "removeRule":
            guard let index = r["index"] as? Int else { break }
            session.editRules { if $0.indices.contains(index) { $0.remove(at: index) } }
        case "moveRule":
            guard let index = r["index"] as? Int, let by = r["by"] as? Int else { break }
            session.editRules { rules in
                let target = index + by
                guard rules.indices.contains(index), rules.indices.contains(target) else { return }
                rules.swapAt(index, target)
            }
        default:
            throw Failure(message: "Unknown command \(command).")
        }
        return nil
    }

    private func rulesInfo() -> [String: Any] {
        let selection = session.selectedRangesExpanded
        let rules = session.activeSheet.conditionalRules.enumerated().map { index, rule -> [String: Any] in
            var entry: [String: Any] = [
                "index": index,
                "ranges": rule.ranges.map { range -> String in
                    let box = range.normalized
                    return box.start == box.end ? box.start.a1 : "\(box.start.a1):\(box.end.a1)"
                }.joined(separator: ", "),
                "touches": rule.ranges.contains { range in selection.contains { $0.intersects(range) } },
            ]
            if let fill = rule.style.fillColorHex { entry["fill"] = fill }
            if let text = rule.style.textColorHex { entry["text"] = text }
            if rule.style.isBold == true { entry["bold"] = true }
            switch rule.kind {
            case .test:
                if let comparison = rule.comparison {
                    entry["category"] = "cellValue"
                    entry["comparison"] = comparison.rawValue
                    entry["values"] = rule.formulas.map { DataValidation.input(for: $0) }
                } else {
                    entry["category"] = "formula"
                    entry["formula"] = rule.formulas.first ?? ""
                }
            case .rank(let count, let isPercent, let isBottom):
                entry["category"] = "topBottom"
                entry["count"] = count
                entry["percent"] = isPercent
                entry["bottom"] = isBottom
            case .average(let isAbove, _, _):
                entry["category"] = "average"
                entry["above"] = isAbove
            case .duplicates(let isUnique):
                entry["category"] = isUnique ? "unique" : "duplicates"
            case .colorScale(let thresholds, let colors):
                entry["category"] = "colorScale"
                entry["stops"] = thresholds.count
                entry["colors"] = colors
            case .dataBar(let bar):
                entry["category"] = "dataBar"
                entry["colors"] = [bar.colorHex]
            case .iconSet:
                entry["category"] = "iconSet"
            }
            return entry
        }
        return ["allowed": session.allowsDataValidation, "rules": rules]
    }

    private static let styles: [String: ConditionalStyle] = [
        "lightRed": ConditionalStyle(fillColorHex: "FFFFC7CE", textColorHex: "FF9C0006"),
        "yellow": ConditionalStyle(fillColorHex: "FFFFEB9C", textColorHex: "FF9C5700"),
        "green": ConditionalStyle(fillColorHex: "FFC6EFCE", textColorHex: "FF006100"),
        "lightRedFill": ConditionalStyle(fillColorHex: "FFFFC7CE"),
        "redText": ConditionalStyle(textColorHex: "FFFF0000"),
        "bold": ConditionalStyle(isBold: true),
    ]

    private func rule(from r: [String: Any]) -> ConditionalRule? {
        let ranges = session.selectedRangesExpanded
        guard !ranges.isEmpty else { return nil }
        var rule = ConditionalRule(ranges: ranges, priority: 0, style: Self.styles[r["style"] as? String ?? ""] ?? Self.styles["lightRed"]!)
        let base = rule.base?.a1 ?? "A1"
        func value(_ key: String, _ fallback: String) -> String {
            DataValidation.formula(fromInput: r[key] as? String ?? "", kind: .decimal) ?? fallback
        }
        let count = max(r["count"] as? Int ?? 10, 1)
        let isPercent = r["percent"] as? Bool ?? false
        switch r["preset"] as? String ?? "" {
        case "greaterThan": (rule.comparison, rule.formulas) = (.greaterThan, [value("value1", "0")])
        case "lessThan": (rule.comparison, rule.formulas) = (.lessThan, [value("value1", "0")])
        case "equalTo": (rule.comparison, rule.formulas) = (.equal, [value("value1", "0")])
        case "between": (rule.comparison, rule.formulas) = (.between, [value("value1", "0"), value("value2", "100")])
        case "textContains":
            let text = (r["value1"] as? String ?? "").replacingOccurrences(of: "\"", with: "\"\"")
            rule.formulas = ["ISNUMBER(SEARCH(\"\(text)\",\(base)))"]
        case "formula":
            let text = (r["value1"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let body = text.hasPrefix("=") ? String(text.dropFirst()) : text
            guard !body.isEmpty else { return nil }
            rule.formulas = [body]
        case "duplicates": rule.kind = .duplicates(isUnique: false)
        case "unique": rule.kind = .duplicates(isUnique: true)
        case "top": rule.kind = .rank(count: count, isPercent: isPercent, isBottom: false)
        case "bottom": rule.kind = .rank(count: count, isPercent: isPercent, isBottom: true)
        case "aboveAverage": rule.kind = .average(isAbove: true, includesEqual: false, deviations: 0)
        case "belowAverage": rule.kind = .average(isAbove: false, includesEqual: false, deviations: 0)
        case "dataBar":
            rule.kind = .dataBar(ConditionalDataBar(colorHex: "FF638EC6"))
        case "colorScale":
            rule.kind = .colorScale(
                thresholds: [.init(kind: .minimum), .init(kind: .percentile, value: "50"), .init(kind: .maximum)],
                colors: ["FFF8696B", "FFFFEB84", "FF63BE7B"])
        case "iconSet":
            let name = "3TrafficLights1"
            let icons = ConditionalIcon.icons(ofSet: name).count
            rule.kind = .iconSet(ConditionalIconSet(name: name, thresholds: (0..<icons).map { index in
                ConditionalThreshold(kind: .percent, value: String(Int((100 * Double(index) / Double(icons)).rounded())))
            }))
        default:
            return nil
        }
        return rule
    }
}

extension WebSession {
    var selectedRangesExpanded: [CellRange] {
        let sheet = activeSheet
        return selectedRanges.map { sheet.expandedToMerges($0).normalized }
    }

    func editRules(_ body: (inout [ConditionalRule]) -> Void) {
        guard allowsDataValidation else { return }
        let index = activeIndex
        var rules = workbook.sheets[index].conditionalRules
        body(&rules)
        change {
            workbook.setConditionalRules(rules, sheetIndex: index)
            workbook.recalculate()
        }
    }
}
