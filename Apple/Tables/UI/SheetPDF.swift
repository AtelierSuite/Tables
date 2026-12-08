import SwiftUI
import TablesEngine
import UIKit

/// Sheets laid out on paper as their page setup asks, as the Mac app prints
/// them: the print area, or every cell out to the last with anything in it,
/// with charts and pictures over them, title rows and columns repeated, and
/// the header and footer in the margins.
@MainActor
enum SheetPDF {
    /// What of the workbook goes on paper.
    enum Scope {
        case workbook
        case sheet
        case selection(CellRange)
    }

    /// The paper a sheet prints on when its page setup names none.
    nonisolated private static var defaultPaper: PaperSize {
        let code = Locale.current.measurementSystem == .us ? 1 : 9
        return PaperSize.known(code: code) ?? PaperSize.known[0]
    }

    static func data(for scope: Scope, of sheet: Worksheet, in workbook: Workbook, fileName: String) -> Data {
        let sheets: [Worksheet]
        var area: CellRange?
        switch scope {
        case .workbook: sheets = workbook.visibleSheets.filter { !$0.isChartSheet }
        case .sheet: sheets = [sheet]
        case .selection(let range):
            sheets = [sheet]
            area = range.normalized
        }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            return Data()
        }
        for printed in sheets {
            let job = Job(sheet: printed, workbook: workbook, fileName: fileName, area: area)
            for index in job.pages.indices {
                var box = CGRect(origin: .zero, size: job.paper)
                let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
                context.beginPDFPage(info as CFDictionary)
                let renderer = ImageRenderer(content: job.view(ofPage: index))
                renderer.proposedSize = ProposedViewSize(job.paper)
                renderer.render { _, draw in draw(context) }
                context.endPDFPage()
            }
        }
        context.closePDF()
        return output as Data
    }

    /// A chart, picture or shape, where it sits on the sheet.
    private struct PrintedObject: Identifiable {
        enum Content {
            case chart(TablesEngine.Chart, ResolvedChart)
            case picture(DrawingPicture, Data)
            case shape(DrawingShape)
        }

        let id: Int
        let frame: CGRect
        let content: Content
    }

    /// Cells drawn somewhere on a page: the page's own, or its title rows or columns.
    private struct Part: Identifiable {
        let id: Int
        var rows: Range<Int>
        var columns: Range<Int>
        var cells: CGRect
        var at: CGPoint
    }

    /// One sheet's pages.
    private struct Job {
        let sheet: Worksheet
        let workbook: Workbook
        let fileName: String
        let setup: PrintSetup
        let metrics: SheetMetrics
        let lookup: SheetLookup
        let objects: [PrintedObject]
        let paper: CGSize
        let content: CGRect
        let scale: CGFloat
        let pages: [PrintPagination.Page]

        @MainActor
        init(sheet: Worksheet, workbook: Workbook, fileName: String, area: CellRange?) {
            self.sheet = sheet
            self.workbook = workbook
            self.fileName = fileName
            let setup = workbook.printSetup(of: sheet.id)
            self.setup = setup
            var printed = sheet
            printed.showsGridLines = setup.page.printsGridlines
            let metrics = SheetMetrics(sheet: printed)
            self.metrics = metrics
            lookup = SheetLookup(sheet)
            let objects = Self.objects(on: sheet, in: workbook, metrics: metrics)
            self.objects = objects

            let areas: [CellRange]
            if let area {
                areas = [area]
            } else if setup.areas.isEmpty {
                areas = [PrintPagination.printedRange(of: sheet, objectFrames: objects.map(\.frame), metrics: metrics)
                    ?? CellRange(CellAddress(row: 0, column: 0))]
            } else {
                areas = setup.areas
            }

            let size = setup.page.paperSize.flatMap(PaperSize.known(code:)) ?? SheetPDF.defaultPaper
            let paper = setup.page.orientation == .landscape
                ? CGSize(width: size.height, height: size.width) : CGSize(width: size.width, height: size.height)
            self.paper = paper
            let margins = setup.page.margins
            var content = CGRect(
                x: margins.left * 72, y: margins.top * 72,
                width: paper.width - (margins.left + margins.right) * 72,
                height: paper.height - (margins.top + margins.bottom) * 72)
            if content.width < 36 || content.height < 36 { content = CGRect(origin: .zero, size: paper) }
            self.content = content

            let scale: CGFloat
            if setup.page.fitsToPages {
                scale = PrintPagination.fittedScale(
                    areas: areas, metrics: metrics, pageSize: content.size, titles: setup.titles,
                    wide: setup.page.fitWide, tall: setup.page.fitTall)
            } else {
                scale = CGFloat(setup.page.printScale)
            }
            self.scale = scale
            let breaks = setup.page.fitsToPages ? (rows: Set<Int>(), columns: Set<Int>()) : sheet.manualPageBreaks
            pages = PrintPagination(
                areas: areas, metrics: metrics,
                pageSize: CGSize(width: content.width / scale, height: content.height / scale),
                titles: setup.titles, rowBreaks: breaks.rows, columnBreaks: breaks.columns).pages
        }

        private static func objects(on sheet: Worksheet, in workbook: Workbook, metrics: SheetMetrics) -> [PrintedObject] {
            var objects: [PrintedObject] = []
            for chart in sheet.charts {
                let frame = chart.placement.frame(in: metrics)
                guard frame.width > 0, frame.height > 0 else { continue }
                objects.append(PrintedObject(id: objects.count, frame: frame, content: .chart(chart, chart.resolved(in: workbook))))
            }
            let controlIDs = Set(sheet.formControls.map(\.id))
            for anchor in sheet.preservedDrawingAnchors {
                guard let placement = anchor.placement, !(anchor.vmlShapeID.map(controlIDs.contains) ?? false) else { continue }
                let frame = placement.frame(in: metrics)
                guard frame.width > 0, frame.height > 0 else { continue }
                if let picture = anchor.picture, let data = workbook.preservedPackage.parts[picture.target] {
                    objects.append(PrintedObject(id: objects.count, frame: frame, content: .picture(picture, data)))
                } else if let shape = anchor.shape {
                    objects.append(PrintedObject(id: objects.count, frame: frame, content: .shape(shape)))
                }
            }
            return objects
        }

        private func frame(rows: Range<Int>, columns: Range<Int>) -> CGRect {
            metrics.frame(for: CellRange(
                start: CellAddress(row: rows.lowerBound, column: columns.lowerBound),
                end: CellAddress(row: rows.upperBound - 1, column: columns.upperBound - 1)))
        }

        private func parts(of page: PrintPagination.Page) -> (parts: [Part], used: CGSize) {
            let titleHeight = page.titleRows.map { frame(rows: $0, columns: page.columns).height } ?? 0
            let titleWidth = page.titleColumns.map { frame(rows: page.rows, columns: $0).width } ?? 0
            var parts = [Part(id: 0, rows: page.rows, columns: page.columns, cells: page.frame,
                              at: CGPoint(x: titleWidth, y: titleHeight))]
            if let rows = page.titleRows {
                parts.append(Part(id: 1, rows: rows, columns: page.columns,
                                  cells: frame(rows: rows, columns: page.columns), at: CGPoint(x: titleWidth, y: 0)))
            }
            if let columns = page.titleColumns {
                parts.append(Part(id: 2, rows: page.rows, columns: columns,
                                  cells: frame(rows: page.rows, columns: columns), at: CGPoint(x: 0, y: titleHeight)))
            }
            if let rows = page.titleRows, let columns = page.titleColumns {
                parts.append(Part(id: 3, rows: rows, columns: columns, cells: frame(rows: rows, columns: columns), at: .zero))
            }
            return (parts, CGSize(width: titleWidth + page.frame.width, height: titleHeight + page.frame.height))
        }

        @MainActor
        func view(ofPage index: Int) -> some View {
            let page = pages[index]
            let (parts, used) = parts(of: page)
            var origin = content.origin
            if setup.page.centersHorizontally { origin.x += max(0, (content.width - used.width * scale) / 2) }
            if setup.page.centersVertically { origin.y += max(0, (content.height - used.height * scale) / 2) }
            let now = Date()
            let fields = HeaderFooterText.Fields(
                page: index + 1, pageCount: pages.count,
                date: now.formatted(date: .numeric, time: .omitted), time: now.formatted(date: .omitted, time: .shortened),
                fileName: fileName, sheetName: sheet.name)

            return ZStack(alignment: .topLeading) {
                Color.white
                ZStack(alignment: .topLeading) {
                    ForEach(parts) { part in
                        cells(of: part)
                    }
                }
                .frame(width: used.width, height: used.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .offset(x: origin.x, y: origin.y)
                margin(setup.page.header, fields: fields)
                    .offset(x: content.minX, y: setup.page.margins.header * 72)
                margin(setup.page.footer, fields: fields)
                    .frame(height: max(0, paper.height - setup.page.margins.footer * 72), alignment: .bottom)
                    .offset(x: content.minX)
            }
            .frame(width: paper.width, height: paper.height, alignment: .topLeading)
            .clipped()
            .environment(\.colorScheme, .light)
        }

        @MainActor
        private func cells(of part: Part) -> some View {
            var contents = SheetGridView.contents(
                of: SheetGridView.TilePlan(id: part.id, rows: part.rows, columns: part.columns),
                in: sheet, lookup: lookup, metrics: metrics)
            // Paper has nothing to tap.
            contents.comments = []
            contents.filterButtons = []
            let covered = contents.covered
            return ZStack(alignment: .topLeading) {
                Canvas(rendersAsynchronously: false) { context, size in
                    context.clip(to: Path(CGRect(origin: .zero, size: size)))
                    CellPainter.paint(
                        contents: contents, rows: part.rows, columns: part.columns,
                        hiddenRows: sheet.hiddenRows, hiddenColumns: sheet.hiddenColumns, covered: covered,
                        metrics: metrics, origin: part.cells.origin, scheme: .light, into: &context)
                }
                .frame(width: part.cells.width, height: part.cells.height)
                ForEach(objects.filter { $0.frame.intersects(part.cells) }) { object in
                    view(of: object)
                        .frame(width: object.frame.width, height: object.frame.height)
                        .offset(x: object.frame.minX - part.cells.minX, y: object.frame.minY - part.cells.minY)
                }
            }
            .frame(width: part.cells.width, height: part.cells.height, alignment: .topLeading)
            .clipped()
            .offset(x: part.at.x, y: part.at.y)
        }

        @MainActor @ViewBuilder
        private func view(of object: PrintedObject) -> some View {
            switch object.content {
            case .chart(let chart, let data): ChartView(chart: chart, data: data)
            case .picture(let picture, let data): PreservedPictureView(picture: picture, data: data)
            case .shape(let shape): DrawingShapeView(shape: shape)
            }
        }

        /// A header or footer: its left, middle and right parts between the side margins.
        @MainActor
        private func margin(_ text: HeaderFooterText, fields: HeaderFooterText.Fields) -> some View {
            ZStack {
                Text(verbatim: HeaderFooterText.printed(text.left, fields: fields))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: HeaderFooterText.printed(text.center, fields: fields))
                    .frame(maxWidth: .infinity, alignment: .center)
                Text(verbatim: HeaderFooterText.printed(text.right, fields: fields))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 10))
            .foregroundStyle(.black)
            .frame(width: content.width)
        }
    }
}

/// The system's share sheet, for a file made on the spot.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A PDF written out to be shared.
struct SharedPDF: Identifiable {
    let id = UUID()
    let url: URL
}
