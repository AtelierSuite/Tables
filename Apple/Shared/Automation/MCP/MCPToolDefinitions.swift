import Foundation

extension MCPTools {
    enum Tool: String, CaseIterable, Sendable {
        case listWorkbooks = "list_workbooks"
        case openWorkbook = "open_workbook"
        case createWorkbook = "create_workbook"
        case saveWorkbook = "save_workbook"
        case readRange = "read_range"
        case findRows = "find_rows"
        case calculate
        case writeCells = "write_cells"
        case appendRows = "append_rows"
        case fillRange = "fill_range"
        case clearRange = "clear_range"
        case sortRange = "sort_range"
        case formatCells = "format_cells"
        case insertLines = "insert_rows_or_columns"
        case deleteLines = "delete_rows_or_columns"
        case addSheet = "add_sheet"
        case renameSheet = "rename_sheet"
        case deleteSheet = "delete_sheet"

        /// Whether read-only mode refuses it. Opening a workbook changes nothing in it.
        var changesWorkbooks: Bool {
            switch self {
            case .listWorkbooks, .openWorkbook, .readRange, .findRows, .calculate: false
            case .createWorkbook, .saveWorkbook, .writeCells, .appendRows, .fillRange, .clearRange, .sortRange,
                 .formatCells, .insertLines, .deleteLines, .addSheet, .renameSheet, .deleteSheet: true
            }
        }
    }
}

extension MCPTools.Tool {
    private struct Details {
        var title: String
        var description: String
        var properties: [String: JSONValue] = [:]
        var required: [String] = []
        var isReadOnly = false
        var isDestructive = false
    }

    private static func text(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    private static func flag(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }

    private static func choice(_ values: [String], _ description: String) -> JSONValue {
        ["type": "string", "enum": JSONValue(values), "description": .string(description)]
    }

    private static let workbook = text(
        "The workbook's name or path from list_workbooks. Can be left out when only one is open.")
    private static let sheetToRead = text("The sheet's name. The one showing when left out.")
    private static let sheetToChange = text("The sheet's name. Can be left out when the workbook has only one.")
    private static let range = text("A range such as \"A1:D20\", \"B:B\" or \"2:5\".")
    private static let cell: JSONValue = ["type": ["string", "number", "boolean", "null"]]

    private static let entryNote = """
        Strings are entered as if typed: "=SUM(B2:B9)" is a formula, "2026-12-24" a date, "¥2,400" a currency amount, \
        and a leading ' keeps text as text. Pass plain numbers as JSON numbers.
        """

    private var details: Details {
        switch self {
        case .listWorkbooks:
            Details(title: "List workbooks", description: """
                Lists the workbooks open in Tables, with each sheet's used range and column headings, the sheet showing \
                and the selected cells. Also gives the recent workbooks and the folders open_workbook can open from, and \
                whether Tables is in read-only mode, where nothing can be changed.
                """, isReadOnly: true)
        case .openWorkbook:
            Details(title: "Open workbook", description: """
                Opens a recent workbook from list_workbooks, or a file inside one of its folders, in a window.
                """,
                    properties: ["workbook": Self.text("A recent workbook's name or path, or the full path of a file in a folder.")], required: ["workbook"])
        case .createWorkbook:
            Details(title: "Create workbook", description: """
                Opens a new, empty workbook in a window. The person chooses where to save it.
                """)
        case .saveWorkbook:
            Details(title: "Save workbook", description: """
                Saves a workbook to its file. Tables also saves by itself, so this is only needed before something else \
                reads the file.
                """, properties: ["workbook": Self.workbook])
        case .readRange:
            Details(title: "Read cells", description: """
                Reads cells as a list of rows. Reads up to \(MCPTools.readLimit) cells; next_range says where to go on from.
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToRead,
                    "range": Self.text("A range such as \"A1:D20\", \"B:B\" or \"2:5\". Everything in the sheet when left out."),
                    "content": Self.choice(["displayed", "formulas"], """
                        "displayed" (the default) gives cells as the sheet shows them; "formulas" gives formulas, and \
                        values without rounding.
                        """),
                ], isReadOnly: true)
        case .findRows:
            Details(title: "Find rows", description: """
                Finds the rows below the headings whose cell in a column meets a condition. Returns up to \
                \(MCPTools.matchLimit) rows with their numbers.
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToRead,
                    "column": Self.text("The column's heading or letter."),
                    "condition": Self.text("A condition as in COUNTIF: \"Taxi\", \">1000\", \"<>Paid\" or \"Tax*\"."),
                ], required: ["column", "condition"], isReadOnly: true)
        case .calculate:
            Details(title: "Calculate", description: """
                Works out an Excel formula against a workbook without changing it, for totals, averages, counts and lookups.
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToRead,
                    "formula": Self.text("A formula such as \"=SUMIF(B:B,\\\"Taxi\\\",C:C)\"."),
                ], required: ["formula"], isReadOnly: true)
        case .writeCells:
            Details(title: "Write cells", description: """
                Writes a block of cells, replacing what they hold and keeping their formatting. \(Self.entryNote) \
                null leaves a cell as it is and "" empties it. Lists any cells left showing an error.
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToChange,
                    "start": Self.text("The block's top left cell, such as \"B2\"."),
                    "rows": ["type": "array", "items": ["type": "array", "items": Self.cell],
                             "description": "The rows, each a list of cells from left to right."],
                ], required: ["start", "rows"], isDestructive: true)
        case .appendRows:
            Details(title: "Add rows", description: """
                Adds rows to the end of a sheet's list, above its totals row if it has one, filling formula columns down. \
                \(Self.entryNote)
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToChange,
                    "rows": ["type": "array", "items": ["type": "object", "additionalProperties": Self.cell],
                             "description": """
                                The rows, each with column headings or letters as its keys, such as \
                                {"Item": "Taxi", "Amount": 2400}. Leave out columns there is nothing for.
                                """],
                ], required: ["rows"])
        case .fillRange:
            Details(title: "Fill range", description: """
                Enters the same content into every cell of a range. A formula is written for the range's first cell, and \
                its relative references move along in the rest.
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToChange, "range": Self.range,
                    "content": ["type": ["string", "number", "boolean"], "description": .string(Self.entryNote)],
                ], required: ["range", "content"], isDestructive: true)
        case .clearRange:
            Details(title: "Clear range", description: "Empties cells, keeping their formatting.", properties: [
                "workbook": Self.workbook, "sheet": Self.sheetToChange, "range": Self.range,
            ], required: ["range"], isDestructive: true)
        case .sortRange:
            Details(title: "Sort range", description: """
                Sorts a range's rows by one column. Include every column of the list so its rows stay together.
                """, properties: [
                    "workbook": Self.workbook, "sheet": Self.sheetToChange, "range": Self.range,
                    "column": Self.text("The heading or letter of the column to sort by."),
                    "order": Self.choice(["ascending", "descending"], "Ascending when left out."),
                    "has_heading_row": Self.flag("Whether the range's first row holds headings, which stay put. True when left out."),
                ], required: ["range", "column"], isDestructive: true)
        case .formatCells:
            Details(title: "Format cells", description: "Changes how cells look. Only the formatting passed is changed.",
                    properties: [
                        "workbook": Self.workbook, "sheet": Self.sheetToChange, "range": Self.range,
                        "number_format": Self.text("An Excel number format such as \"#,##0.00\", \"0%\", \"yyyy-mm-dd\" or \"General\"."),
                        "bold": Self.flag("Bold text."), "italic": Self.flag("Italic text."),
                        "underline": Self.flag("Underlined text."), "strikethrough": Self.flag("Struck through text."),
                        "wrap_text": Self.flag("Wrap long text within the cell."),
                        "font_size": ["type": "number", "minimum": 4, "maximum": 400],
                        "text_color": ["type": ["string", "null"], "description": "Such as \"#CC0000\"; null for the default."],
                        "fill_color": ["type": ["string", "null"], "description": "Such as \"#FFF2CC\"; null for none."],
                        "horizontal_alignment": Self.choice(["automatic", "left", "center", "right"], "Where text sits in the cell."),
                    ], required: ["range"])
        case .insertLines:
            Details(title: "Insert rows or columns", description: """
                Inserts empty rows or columns. Formulas follow the cells they refer to.
                """, properties: Self.lines("The row number or column letter to insert before."), required: ["axis", "at"])
        case .deleteLines:
            Details(title: "Delete rows or columns", description: "Deletes whole rows or columns and closes the gap.",
                    properties: Self.lines("The first row number or column letter to delete."), required: ["axis", "at"],
                    isDestructive: true)
        case .addSheet:
            Details(title: "Add sheet", description: "Adds an empty sheet to the end of a workbook.",
                    properties: ["workbook": Self.workbook, "name": Self.text("The new sheet's name.")])
        case .renameSheet:
            Details(title: "Rename sheet", description: "Renames a sheet. Formulas that refer to it follow.", properties: [
                "workbook": Self.workbook, "sheet": Self.text("The sheet's name now."), "name": Self.text("Its new name."),
            ], required: ["sheet", "name"])
        case .deleteSheet:
            Details(title: "Delete sheet", description: "Deletes a sheet and everything on it.",
                    properties: ["workbook": Self.workbook, "sheet": Self.text("The sheet's name.")],
                    required: ["sheet"], isDestructive: true)
        }
    }

    private static func lines(_ at: String) -> [String: JSONValue] {
        [
            "workbook": workbook, "sheet": sheetToChange, "axis": choice(["rows", "columns"], "Which to change."),
            "at": text(at), "count": ["type": "integer", "minimum": 1, "description": "How many. One when left out."],
        ]
    }

    var title: String { details.title }
    var description: String { details.description }
    var isReadOnly: Bool { details.isReadOnly }
    var isDestructive: Bool { details.isDestructive }

    var inputSchema: JSONValue {
        let details = details
        return [
            "type": "object", "properties": .object(details.properties), "required": JSONValue(details.required),
            "additionalProperties": false,
        ]
    }

    /// Holds arguments to the tool's own schema, so a misspelt or mistyped
    /// one is reported instead of ignored.
    func check(_ arguments: [String: JSONValue]) throws {
        let details = details
        for name in details.required where arguments[name] == nil {
            throw MCPTools.Failure("\(name) is missing.")
        }
        for (name, value) in arguments {
            guard let schema = details.properties[name] else {
                throw MCPTools.Failure("\(rawValue) doesn't take \(name). It takes: "
                    + details.properties.keys.sorted().joined(separator: ", ") + ".")
            }
            let types = schema["type"]?.array?.compactMap(\.string) ?? [schema["type"]?.string ?? ""]
            guard types.contains(where: { Self.matches(value, $0) }) else {
                throw MCPTools.Failure("\(name) takes a value of type \(types.joined(separator: " or ")).")
            }
            if let choices = schema["enum"]?.array, !choices.contains(value) {
                throw MCPTools.Failure("\(name) takes one of: \(choices.compactMap(\.string).joined(separator: ", ")).")
            }
        }
    }

    private static func matches(_ value: JSONValue, _ type: String) -> Bool {
        switch (value, type) {
        case (.null, "null"), (.bool, "boolean"), (.number, "number"), (.string, "string"),
             (.array, "array"), (.object, "object"): true
        case (.number(let number), "integer"): number == number.rounded()
        default: false
        }
    }
}
