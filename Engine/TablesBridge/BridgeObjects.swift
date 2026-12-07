import Foundation
import TablesEngine

/// Pictures and shapes: a sheet's objects read out for drawing, and adding, changing, placing and removing one.
extension Bridge {
    func performObjects(_ command: String, _ r: [String: Any]) throws -> Any? {
        func objectID() -> UUID? { (r["object"] as? String).flatMap(UUID.init(uuidString:)) }
        func frame() -> CGRect? {
            guard let x = number(r["x"]), let y = number(r["y"]), let width = number(r["w"]), let height = number(r["h"])
            else { return nil }
            return CGRect(x: max(0, x), y: max(0, y), width: max(8, width), height: max(8, height))
        }
        switch command {
        case "addShape":
            guard let kind = DrawingShape.Kind(rawValue: r["kind"] as? String ?? ""), let frame = frame(),
                  let id = session.addObject({ $0.addShape(kind, to: $1, frame: frame) }) else { break }
            return ["object": id.uuidString]
        case "addPicture":
            guard let image = (r["data"] as? String).flatMap({ Data(base64Encoded: $0) }), let frame = frame(),
                  let id = session.addObject({
                      $0.addPicture(image, fileExtension: r["type"] as? String ?? "", to: $1, frame: frame)
                  })
            else { throw Failure(message: String(localized: "Error.Picture.Unreadable", bundle: nil)) }
            return ["object": id.uuidString]
        case "objectImage":
            guard let id = objectID(),
                  let picture = session.activeSheet.preservedDrawingAnchors.first(where: { $0.id == id })?.picture,
                  let image = session.workbook.preservedPackage.parts[picture.target] else { break }
            let kind = (picture.target as NSString).pathExtension.lowercased()
            let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "bmp": "image/bmp"]
            return ["data": image.base64EncodedString(), "type": types[kind] ?? "application/octet-stream"]
        case "placeObject":
            guard let id = objectID(), let frame = frame() else { break }
            session.updateObject(id, layout: true) { anchor, sheet in anchor.place(at: frame, in: sheet) }
        case "updateObject":
            guard let id = objectID() else { break }
            session.updateObject(id) { anchor, sheet in
                if var shape = anchor.shape, let look = r["shape"] as? [String: Any] {
                    if look.keys.contains("fill") { shape.fillHex = look["fill"] as? String }
                    if look.keys.contains("outline") { shape.outlineHex = look["outline"] as? String }
                    if let width = self.number(look["outlineWidth"]) { shape.outlineWidth = min(max(width, 0.25), 24) }
                    if let text = look["text"] as? String { shape.text = text }
                    if let color = look["textColor"] as? String { shape.textHex = color }
                    if let size = self.number(look["fontSize"]) { shape.fontSize = min(max(size, 6), 96) }
                    if let align = (look["align"] as? String).flatMap(DrawingShape.TextAlignment.init(rawValue:)) {
                        shape.textAlignment = align
                    }
                    if let anchor = (look["anchor"] as? String).flatMap(DrawingShape.TextAnchor.init(rawValue:)) {
                        shape.textAnchor = anchor
                    }
                    if shape.kind.isLine {
                        if let start = look["arrowStart"] as? Bool { shape.hasArrowAtStart = start }
                        if let end = look["arrowEnd"] as? Bool { shape.hasArrowAtEnd = end }
                        shape.kind = shape.hasArrowAtStart || shape.hasArrowAtEnd ? .arrow : .line
                    }
                    if let turn = self.number(r["rotation"]) { shape.rotation = turn.truncatingRemainder(dividingBy: 360) }
                    anchor.setShape(shape)
                }
                if anchor.picture != nil, let crop = r["crop"] as? [Any], crop.count == 4 {
                    let edges = crop.map { self.number($0) ?? 0 }
                    anchor.setCrop(left: edges[0], top: edges[1], right: edges[2], bottom: edges[3])
                }
                if let turn = self.number(r["rotation"]) { anchor.setRotation(turn) }
                if let alt = r["alt"] as? String { anchor.setAltText(alt) }
                if let anchoring = (r["anchoring"] as? String).flatMap(DrawingAnchoring.init(rawValue:)),
                   let frame = anchor.placement?.frame(in: SheetMetrics(sheet: sheet)) {
                    anchor.setAnchoring(anchoring, frame: frame, in: sheet)
                }
            }
        case "deleteObject":
            guard let id = objectID() else { break }
            session.deleteObject(id)
        default:
            return try performPrint(command, r)
        }
        return nil
    }

    /// The pictures and shapes on a sheet, as the grid draws them among its charts.
    func objects(of sheet: Worksheet) -> [[String: Any]] {
        guard !sheet.isChartSheet, !sheet.preservedDrawingAnchors.isEmpty else { return [] }
        let metrics = session.metrics(of: sheet)
        let controls = Set(sheet.formControls.map(\.id))
        return sheet.preservedDrawingAnchors.compactMap { anchor -> [String: Any]? in
            guard let placement = anchor.placement, !(anchor.vmlShapeID.map(controls.contains) ?? false),
                  anchor.picture != nil || anchor.shape != nil else { return nil }
            let frame = placement.frame(in: metrics)
            guard frame.width > 0, frame.height > 0 else { return nil }
            var entry: [String: Any] = [
                "id": anchor.id.uuidString, "object": true,
                "frame": [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)],
                "rotation": anchor.rotation, "alt": anchor.altText, "anchoring": anchor.anchoring.rawValue,
                "editable": anchor.isEditable, "movable": !anchor.locks.noMove, "sizable": !anchor.locks.noResize,
                "keepsAspect": anchor.locks.noChangeAspect,
            ]
            if let picture = anchor.picture {
                let size = session.workbook.preservedPackage.parts[picture.target]?.count ?? 0
                entry["picture"] = [
                    "key": "\(picture.target)|\(size)",
                    "crop": [picture.cropLeft, picture.cropTop, picture.cropRight, picture.cropBottom].map { max(0, $0) },
                ] as [String: Any]
            } else if let shape = anchor.shape {
                entry["shape"] = [
                    "kind": shape.kind.rawValue, "fill": shape.fillHex ?? NSNull(), "outline": shape.outlineHex ?? NSNull(),
                    "outlineWidth": shape.outlineWidth, "text": shape.text, "textColor": shape.textHex,
                    "fontSize": shape.fontSize, "align": shape.textAlignment.rawValue, "anchor": shape.textAnchor.rawValue,
                    "flipH": shape.flipsHorizontally, "flipV": shape.flipsVertically,
                    "arrowStart": shape.hasArrowAtStart, "arrowEnd": shape.hasArrowAtEnd,
                ] as [String: Any]
            }
            return entry
        }
    }
}

extension WebSession {
    func addObject(_ make: (inout Workbook, Worksheet.ID) -> UUID?) -> UUID? {
        let index = activeIndex
        guard allowsCharts, !workbook.sheets[index].isChartSheet else { return nil }
        var made: UUID?
        change(layout: true) { made = make(&workbook, workbook.sheets[index].id) }
        guard let made, workbook.sheets[index].preservedDrawingAnchors.contains(where: { $0.id == made }) else { return nil }
        return made
    }

    func updateObject(_ id: UUID, layout: Bool = false, _ body: (inout PreservedDrawingAnchor, Worksheet) -> Void) {
        let index = activeIndex
        guard allowsCharts,
              let at = workbook.sheets[index].preservedDrawingAnchors.firstIndex(where: { $0.id == id }) else { return }
        change(layout: layout) {
            if layout, let frame = workbook.sheets[index].preservedDrawingAnchors[at].placement?
                .frame(in: SheetMetrics(sheet: workbook.sheets[index])) {
                workbook.sheets[index].grow(toContain: frame)
            }
            var anchor = workbook.sheets[index].preservedDrawingAnchors[at]
            body(&anchor, workbook.sheets[index])
            workbook.sheets[index].preservedDrawingAnchors[at] = anchor
        }
    }

    func deleteObject(_ id: UUID) {
        let index = activeIndex
        guard allowsCharts else { return }
        change { workbook.sheets[index].preservedDrawingAnchors.removeAll { $0.id == id } }
    }
}
