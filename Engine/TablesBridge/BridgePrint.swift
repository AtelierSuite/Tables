import Foundation
import TablesEngine

/// Printing: the sheet's page setup, and its pages laid out on a sheet of paper.
extension Bridge {
    func performPrint(_ command: String, _ r: [String: Any]) throws -> Any? {
        switch command {
        case "pageSetup":
            return pageSetup()
        case "setPageSetup":
            try setPageSetup(r)
        case "printLayout":
            return printLayout(r)
        default:
            throw Failure(message: "Unknown command \(command).")
        }
        return nil
    }

    private func pageSetup() -> [String: Any] {
        let setup = session.workbook.printSetup(of: session.activeSheet.id)
        let page = setup.page
        func texts(_ text: HeaderFooterText) -> [String: Any] { ["left": text.left, "center": text.center, "right": text.right] }
        let box = session.selection.normalized
        return [
            "landscape": page.orientation == .landscape, "scale": page.scale,
            "fits": page.fitsToPages, "fitWide": page.fitWide, "fitTall": page.fitTall,
            "margins": [
                "left": page.margins.left, "right": page.margins.right, "top": page.margins.top, "bottom": page.margins.bottom,
                "header": page.margins.header, "footer": page.margins.footer,
            ],
            "gridlines": page.printsGridlines, "centerH": page.centersHorizontally, "centerV": page.centersVertically,
            "header": texts(page.header), "footer": texts(page.footer),
            "areas": PrintSetup.areasText(setup.areas), "titleRows": setup.titles.rowsText, "titleColumns": setup.titles.columnsText,
            "selection": PrintSetup.areasText([box]),
        ]
    }

    private func setPageSetup(_ r: [String: Any]) throws {
        let id = session.activeSheet.id
        var setup = session.workbook.printSetup(of: id)
        guard let areas = PrintSetup.areas(fromText: r["areas"] as? String ?? PrintSetup.areasText(setup.areas)),
              let rows = PrintTitles.rows(fromText: r["titleRows"] as? String ?? setup.titles.rowsText),
              let columns = PrintTitles.columns(fromText: r["titleColumns"] as? String ?? setup.titles.columnsText) else {
            throw Failure(message: String(localized: "PageSetup.InvalidRange", bundle: nil))
        }
        setup.areas = areas
        setup.titles = PrintTitles(rows: rows, columns: columns)
        if let landscape = r["landscape"] as? Bool { setup.page.orientation = landscape ? .landscape : .portrait }
        if let scale = number(r["scale"]) { setup.page.scale = min(max(Int(scale), 10), 400) }
        if let fits = r["fits"] as? Bool { setup.page.fitsToPages = fits }
        if let wide = number(r["fitWide"]) { setup.page.fitWide = max(Int(wide), 0) }
        if let tall = number(r["fitTall"]) { setup.page.fitTall = max(Int(tall), 0) }
        if let margins = r["margins"] as? [String: Any] {
            func inches(_ key: String, _ current: Double) -> Double { number(margins[key]).map { max($0, 0) } ?? current }
            setup.page.margins.left = inches("left", setup.page.margins.left)
            setup.page.margins.right = inches("right", setup.page.margins.right)
            setup.page.margins.top = inches("top", setup.page.margins.top)
            setup.page.margins.bottom = inches("bottom", setup.page.margins.bottom)
            setup.page.margins.header = inches("header", setup.page.margins.header)
            setup.page.margins.footer = inches("footer", setup.page.margins.footer)
        }
        if let gridlines = r["gridlines"] as? Bool { setup.page.printsGridlines = gridlines }
        if let center = r["centerH"] as? Bool { setup.page.centersHorizontally = center }
        if let center = r["centerV"] as? Bool { setup.page.centersVertically = center }
        func texts(_ key: String, _ current: HeaderFooterText) -> HeaderFooterText {
            guard let given = r[key] as? [String: Any] else { return current }
            var text = current
            text.left = given["left"] as? String ?? text.left
            text.center = given["center"] as? String ?? text.center
            text.right = given["right"] as? String ?? text.right
            return text
        }
        setup.page.header = texts("header", setup.page.header)
        setup.page.footer = texts("footer", setup.page.footer)
        let edited = setup
        session.change { session.workbook.setPrintSetup(edited, of: id) }
    }

    /// The sheet's pages on paper of the size given in points: the pieces of the
    /// sheet each shows and where they sit, and the header and footer lines.
    private func printLayout(_ r: [String: Any]) -> [String: Any] {
        let sheet = session.activeSheet
        var printed = sheet
        printed.showsGridLines = true
        let metrics = SheetMetrics(sheet: printed)
        let setup = session.workbook.printSetup(of: sheet.id)
        let drawings = charts(of: sheet) + objects(of: sheet)
        let frames = drawings.compactMap { drawing -> CGRect? in
            guard let frame = drawing["frame"] as? [Double], frame.count == 4 else { return nil }
            return CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
        }
        let areas = setup.areas.isEmpty
            ? [PrintPagination.printedRange(of: sheet, objectFrames: frames, metrics: metrics) ?? CellRange(CellAddress(row: 0, column: 0))]
            : setup.areas
        let paper = CGSize(width: number(r["paperWidth"]) ?? 612, height: number(r["paperHeight"]) ?? 792)
        let margins = setup.page.margins
        var content = CGRect(
            x: margins.left * 72, y: margins.top * 72,
            width: paper.width - (margins.left + margins.right) * 72,
            height: paper.height - (margins.top + margins.bottom) * 72)
        if content.width < 36 || content.height < 36 { content = CGRect(origin: .zero, size: paper) }

        let scale: CGFloat
        if setup.page.fitsToPages {
            scale = PrintPagination.fittedScale(
                areas: areas, metrics: metrics, pageSize: content.size, titles: setup.titles,
                wide: setup.page.fitWide, tall: setup.page.fitTall)
        } else {
            scale = CGFloat(setup.page.printScale)
        }
        let breaks = setup.page.fitsToPages ? (rows: Set<Int>(), columns: Set<Int>()) : sheet.manualPageBreaks
        let pagination = PrintPagination(
            areas: areas, metrics: metrics,
            pageSize: CGSize(width: content.width / scale, height: content.height / scale),
            titles: setup.titles, rowBreaks: breaks.rows, columnBreaks: breaks.columns)

        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        let date = formatter.string(from: Date())
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let time = formatter.string(from: Date())

        func frame(rows: Range<Int>, columns: Range<Int>) -> CGRect {
            metrics.frame(for: CellRange(
                start: CellAddress(row: rows.lowerBound, column: columns.lowerBound),
                end: CellAddress(row: rows.upperBound - 1, column: columns.upperBound - 1)))
        }
        let pages = pagination.pages.enumerated().map { index, page -> [String: Any] in
            let titleHeight = page.titleRows.map { frame(rows: $0, columns: page.columns).height } ?? 0
            let titleWidth = page.titleColumns.map { frame(rows: page.rows, columns: $0).width } ?? 0
            var origin = content.origin
            if setup.page.centersHorizontally { origin.x += max(0, (content.width - (titleWidth + page.frame.width) * scale) / 2) }
            if setup.page.centersVertically { origin.y += max(0, (content.height - (titleHeight + page.frame.height) * scale) / 2) }
            var parts: [(cells: CGRect, at: CGPoint)] = [(page.frame, CGPoint(x: titleWidth, y: titleHeight))]
            if let rows = page.titleRows { parts.append((frame(rows: rows, columns: page.columns), CGPoint(x: titleWidth, y: 0))) }
            if let columns = page.titleColumns { parts.append((frame(rows: page.rows, columns: columns), CGPoint(x: 0, y: titleHeight))) }
            if let rows = page.titleRows, let columns = page.titleColumns { parts.append((frame(rows: rows, columns: columns), .zero)) }

            let fields = HeaderFooterText.Fields(
                page: index + 1, pageCount: pagination.pages.count, date: date, time: time,
                fileName: session.document.fileName, sheetName: sheet.name)
            var lines: [[String: Any]] = []
            for (text, isHeader) in [(setup.page.header, true), (setup.page.footer, false)] {
                for (code, alignment) in [(text.left, "left"), (text.center, "center"), (text.right, "right")] {
                    let shown = HeaderFooterText.printed(code, fields: fields)
                    if !shown.isEmpty { lines.append(["text": shown, "align": alignment, "header": isHeader]) }
                }
            }
            return [
                "parts": parts.map { part in
                    [
                        "x": Double(part.cells.minX), "y": Double(part.cells.minY),
                        "w": Double(part.cells.width), "h": Double(part.cells.height),
                        "px": Double(origin.x + part.at.x * scale), "py": Double(origin.y + part.at.y * scale),
                    ]
                },
                "lines": lines,
            ]
        }
        return [
            "pages": pages, "drawings": drawings, "scale": Double(scale), "landscape": setup.page.orientation == .landscape,
            "contentX": Double(content.minX), "contentWidth": Double(content.width),
            "headerY": margins.header * 72, "footerY": margins.footer * 72,
        ]
    }
}
