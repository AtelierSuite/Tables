import Foundation
import TablesEngine

/// Charts: a sheet's charts with their data read out for drawing, and adding, changing, placing and removing one.
extension Bridge {
    func performCharts(_ command: String, _ r: [String: Any]) throws -> Any? {
        func chartID() -> Chart.ID? { (r["chart"] as? String).flatMap(UUID.init(uuidString:)) }
        switch command {
        case "numbersCharts":
            let sheet = session.activeSheet
            let items = sheet.numbersCharts.map { chart -> [String: Any] in
                var item: [String: Any] = [
                    "id": String(chart.id), "title": chart.title, "legend": chart.showsLegend,
                    "alt": chart.altText, "editable": chart.isEditable
                ]
                if let frame = chart.frame {
                    item["frame"] = ["x": Double(frame.x), "y": Double(frame.y),
                                     "width": Double(frame.width), "height": Double(frame.height)]
                    item["canResize"] = frame.canResize
                }
                if let preview = chart.preview { item["preview"] = charts(of: sheet, plots: [preview]).first }
                return item
            }
            return ["charts": items]
        case "updateNumbersChart":
            guard let raw = r["chart"] as? String, let id = UInt64(raw),
                  let index = session.activeSheet.numbersCharts.firstIndex(where: { $0.id == id && $0.isEditable }) else {
                throw NumbersEditPolicy.Violation.structure
            }
            let sheet = session.activeIndex
            var chart = session.activeSheet.numbersCharts[index]
            if let title = r["title"] as? String { chart.title = title }
            if let legend = r["legend"] as? Bool { chart.showsLegend = legend }
            if let alt = r["alt"] as? String { chart.altText = alt }
            if let raw = r["frame"] {
                guard let values = raw as? [String: Any], var frame = chart.frame else {
                    throw NumbersEditPolicy.Violation.structure
                }
                for (key, value) in values {
                    guard let n = number(value) else { throw NumbersEditPolicy.Violation.structure }
                    switch key {
                    case "x": frame.x = Float(n)
                    case "y": frame.y = Float(n)
                    case "width" where frame.canResize: frame.width = Float(n)
                    case "height" where frame.canResize: frame.height = Float(n)
                    default: throw NumbersEditPolicy.Violation.structure
                    }
                }
                guard frame.isValid else { throw NumbersEditPolicy.Violation.structure }
                chart.frame = frame
            }
            session.change { session.workbook.sheets[sheet].numbersCharts[index] = chart }
        case "charts":
            let sheet = (r["id"] as? String).flatMap(UUID.init(uuidString:)).flatMap { session.workbook[$0] } ?? session.activeSheet
            return ["charts": charts(of: sheet), "objects": r["chartsOnly"] as? Bool == true ? [] : objects(of: sheet), "allowed": session.allowsCharts, "kinds": ChartKind.allCases.map { ["id": $0.rawValue, "label": $0.label] }]
        case "addChart":
            guard let kind = ChartKind(rawValue: r["kind"] as? String ?? "") else { break }
            guard let id = session.addChart(kind) else {
                throw Failure(message: String(localized: "Error.Chart.NoData", bundle: nil))
            }
            return ["chart": id.uuidString]
        case "updateChart":
            guard let id = chartID() else { break }
            session.updateChart(id) { chart in
                if let kind = (r["kind"] as? String).flatMap(ChartKind.init(rawValue:)), kind != chart.kind {
                    chart.kind = kind
                    for index in chart.series.indices { chart.series[index].plotKind = nil }
                    if !kind.supportsGrouping { chart.grouping = .standard }
                    if kind.isRadial { chart.variesColors = true }
                }
                if let grouping = (r["grouping"] as? String).flatMap(ChartGrouping.init(rawValue:)), chart.kind.supportsGrouping {
                    chart.grouping = grouping
                }
                if let title = r["title"] as? String {
                    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    chart.showsAutomaticTitle = false
                    chart.title = text.isEmpty ? nil : ChartTitle(text: text, textStyle: chart.title?.textStyle ?? ChartTextStyle())
                }
                if let legend = r["legend"] as? String {
                    chart.legend = ChartLegendPosition(rawValue: legend)
                }
            }
        case "placeChart":
            guard let id = chartID(), let x = number(r["x"]), let y = number(r["y"]),
                  let width = number(r["w"]), let height = number(r["h"]) else { break }
            session.placeChart(id, at: CGRect(x: x, y: y, width: width, height: height))
        case "deleteChart":
            guard let id = chartID() else { break }
            session.deleteChart(id)
        default:
            return try performObjects(command, r)
        }
        return nil
    }

    private func charts(of sheet: Worksheet, plots: [Chart]? = nil) -> [[String: Any]] {
        let charts = plots ?? sheet.charts
        guard !charts.isEmpty else { return [] }
        let metrics = session.metrics(of: sheet)
        func numbers(_ values: [Double?]) -> [Any] { values.map { $0.map { $0.isFinite ? $0 as Any : NSNull() } ?? NSNull() } }
        func bound(_ value: Double?) -> Any { value.flatMap { $0.isFinite ? $0 as Any : nil } ?? NSNull() }
        func axis(_ axis: ChartAxis) -> [String: Any] {
            [
                "visible": axis.isVisible, "title": axis.title?.text ?? "", "gridlines": axis.showsMajorGridlines,
                "minimum": bound(axis.minimum), "maximum": bound(axis.maximum), "reversed": axis.isReversed,
            ]
        }
        return charts.map { chart in
            let resolved = chart.resolved(in: session.workbook)
            let frame = chart.placement.frame(in: metrics)
            return [
                "id": chart.id.uuidString, "name": chart.name, "kind": chart.kind.rawValue, "grouping": chart.grouping.rawValue,
                "title": resolved.title ?? "", "ownTitle": chart.title?.text ?? "", "legend": chart.legend?.rawValue ?? "",
                "frame": sheet.isChartSheet ? NSNull() : [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)] as Any,
                "categories": resolved.categories,
                "verticalMarks": resolved.verticalMarks(for: chart).map { mark -> [String: Any] in
                    ["index": mark.category, "low": mark.low, "high": mark.high,
                     "color": mark.color ?? "FF808080", "width": mark.width, "bar": mark.isBar, "dash": mark.dash]
                },
                "series": resolved.series.enumerated().map { index, series -> [String: Any] in
                    let source = chart.series.indices.contains(index) ? chart.series[index] : ChartSeries()
                    return [
                        "name": series.name, "values": numbers(series.values), "x": numbers(series.xValues), "sizes": numbers(series.sizes),
                        "color": series.colorHex, "kind": series.kind.rawValue,
                        "pointColors": Dictionary(uniqueKeysWithValues: series.pointColors.map { (String($0.key), $0.value) }),
                        "line": source.showsLine, "markers": source.showsMarkers, "smooth": source.isSmooth,
                        "labels": series.dataLabels.showsValue,
                    ]
                },
                "accents": resolved.accents, "percent": resolved.valueFormat.contains("%"),
                "varies": chart.variesColors, "hole": chart.holeSize, "angle": chart.firstSliceAngle,
                "background": chart.backgroundColorHex ?? NSNull(), "border": chart.hasBorder,
                "valueAxis": axis(chart.valueAxis), "categoryAxis": axis(chart.categoryAxis),
                "alt": chart.altText ?? "",
            ]
        }
    }
}

extension WebSession {
    var allowsCharts: Bool { !document.isPlainText && !document.isNumbers }

    private static let defaultChartSize = CGSize(width: 360, height: 216)

    /// Charts the selection, beside its data. Nil when the cells hold nothing to plot.
    func addChart(_ kind: ChartKind) -> Chart.ID? {
        let index = activeIndex
        let sheet = workbook.sheets[index]
        guard allowsCharts, !sheet.isChartSheet,
              let layout = ChartBuilder.layout(of: selection, in: sheet, for: kind),
              var chart = ChartBuilder.chart(kind, from: layout.range, in: sheet, named: sheet.uniqueChartName()) else { return nil }
        let metrics = SheetMetrics(sheet: sheet)
        let data = metrics.frame(for: layout.range)
        let frame = CGRect(
            x: data.maxX + metrics.width(ofColumn: layout.range.normalized.end.column + 1) / 2 + 12, y: data.minY,
            width: Self.defaultChartSize.width, height: Self.defaultChartSize.height)
        change(layout: true) {
            workbook.sheets[index].grow(toContain: frame)
            chart.placement = ChartPlacement(frame: frame, in: workbook.sheets[index])
            workbook.sheets[index].charts.append(chart)
        }
        return workbook.sheets[index].charts.contains { $0.id == chart.id } ? chart.id : nil
    }

    func updateChart(_ id: Chart.ID, _ body: (inout Chart) -> Void) {
        let index = activeIndex
        guard allowsCharts, let at = workbook.sheets[index].charts.firstIndex(where: { $0.id == id }) else { return }
        change { body(&workbook.sheets[index].charts[at]) }
    }

    /// Puts a chart at a rectangle in sheet points at 100% zoom.
    func placeChart(_ id: Chart.ID, at frame: CGRect) {
        let index = activeIndex
        guard allowsCharts, let at = workbook.sheets[index].charts.firstIndex(where: { $0.id == id }) else { return }
        let clamped = CGRect(x: max(0, frame.minX), y: max(0, frame.minY), width: max(48, frame.width), height: max(36, frame.height))
        change(layout: true) {
            workbook.sheets[index].grow(toContain: clamped)
            let editAs = workbook.sheets[index].charts[at].placement.editAs
            var placement = ChartPlacement(frame: clamped, in: workbook.sheets[index])
            placement.editAs = editAs
            workbook.sheets[index].charts[at].placement = placement
        }
    }

    func deleteChart(_ id: Chart.ID) {
        let index = activeIndex
        guard allowsCharts, !workbook.sheets[index].isChartSheet else { return }
        change { workbook.sheets[index].charts.removeAll { $0.id == id } }
    }
}
