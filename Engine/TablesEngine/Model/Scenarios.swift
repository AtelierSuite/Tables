import Foundation

/// A named set of values for some of a sheet's cells, to switch between.
public struct Scenario: Hashable, Sendable {
    public var name: String
    public var comment: String
    /// What each cell holds in this scenario, as it would be typed.
    public var values: [(address: CellAddress, text: String)]

    public init(name: String, comment: String = "", values: [(address: CellAddress, text: String)]) {
        self.name = name
        self.comment = comment
        self.values = values
    }

    public static func == (lhs: Scenario, rhs: Scenario) -> Bool {
        lhs.name == rhs.name && lhs.comment == rhs.comment
            && lhs.values.map(\.address) == rhs.values.map(\.address) && lhs.values.map(\.text) == rhs.values.map(\.text)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(values.map(\.text))
    }
}

extension Worksheet {
    /// The sheet's scenarios, read from and written to its `<scenarios>`.
    public var scenarios: [Scenario] {
        get {
            guard let kept = preservedElements.first(where: { $0.name == "scenarios" }),
                  let root = try? XMLLite.parse(Data(kept.xml.utf8)) else { return [] }
            return root.children(named: "scenario").compactMap { element in
                guard let name = element.attribute("name") else { return nil }
                let values = element.children(named: "inputCells").compactMap { input -> (address: CellAddress, text: String)? in
                    guard let address = input.attribute("r").flatMap(CellAddress.init(a1:)) else { return nil }
                    return (address, input.attribute("val") ?? "")
                }
                return Scenario(name: name, comment: element.attribute("comment") ?? "", values: values)
            }
        }
        set {
            preservedElements.removeAll { $0.name == "scenarios" }
            guard !newValue.isEmpty else { return }
            var xml = "<scenarios current=\"0\" show=\"0\">"
            for scenario in newValue {
                xml += "<scenario name=\"\(XMLLite.escape(scenario.name))\" count=\"\(scenario.values.count)\""
                if !scenario.comment.isEmpty { xml += " comment=\"\(XMLLite.escape(scenario.comment))\"" }
                xml += ">"
                for value in scenario.values {
                    xml += "<inputCells r=\"\(value.address.a1)\" val=\"\(XMLLite.escape(value.text))\"/>"
                }
                xml += "</scenario>"
            }
            preservedElements.append(PreservedElement(name: "scenarios", xml: xml + "</scenarios>"))
        }
    }

    /// Saves what the cells of `range` hold now as a scenario called `name`,
    /// replacing one of that name. Formulas are not inputs and are left out.
    /// False when the name is empty or no cell qualifies.
    @discardableResult
    public mutating func saveScenario(named name: String, from range: CellRange) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let box = range.normalized
        guard !name.isEmpty, box.rowRange.count * box.columnRange.count <= 32 else { return false }
        var values: [(address: CellAddress, text: String)] = []
        for row in box.rowRange {
            for column in box.columnRange {
                let address = CellAddress(row: row, column: column)
                guard self[address].formula == nil, !self[address].isSpilled else { continue }
                values.append((address, self[address].editableText))
            }
        }
        guard !values.isEmpty else { return false }
        var all = scenarios
        let scenario = Scenario(name: name, values: values)
        if let index = all.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            all[index] = scenario
        } else {
            all.append(scenario)
        }
        scenarios = all
        return true
    }

    public mutating func removeScenario(named name: String) {
        scenarios = scenarios.filter { $0.name != name }
    }
}

extension Workbook {
    /// Puts a scenario's values into its cells. False when the sheet has none of that name.
    @discardableResult
    public mutating func showScenario(named name: String, on sheetID: Worksheet.ID) -> Bool {
        guard let index = index(of: sheetID),
              let scenario = sheets[index].scenarios.first(where: { $0.name == name }) else { return false }
        for value in scenario.values where sheets[index].contains(value.address) {
            sheets[index][value.address] = CellInputParser.cell(from: value.text, replacing: sheets[index][value.address])
        }
        recalculate()
        return true
    }
}
