import Foundation

/// How an object follows the cells under it.
public enum DrawingAnchoring: String, CaseIterable, Hashable, Sendable {
    /// Moves and sizes with the cells.
    case twoCell
    /// Moves with the cells and keeps its size.
    case oneCell
    /// Stays where it is on the page.
    case absolute

    var elementName: String {
        switch self {
        case .twoCell: return "twoCellAnchor"
        case .oneCell: return "oneCellAnchor"
        case .absolute: return "absoluteAnchor"
        }
    }
}

extension DrawingShape {
    /// What a new shape of each kind looks like.
    public static func new(_ kind: Kind) -> DrawingShape {
        switch kind {
        case .line, .arrow:
            var shape = DrawingShape(kind: kind, fillHex: nil, outlineHex: "4472C4", outlineWidth: 1.5)
            shape.hasArrowAtEnd = kind == .arrow
            return shape
        case .textBox:
            return DrawingShape(kind: kind, fillHex: "FFFFFF", outlineHex: "7F7F7F", outlineWidth: 0.75)
        default:
            return DrawingShape(
                kind: kind, fillHex: "4472C4", outlineHex: "2F528F", outlineWidth: 1, textHex: "FFFFFF",
                textAlignment: .center, textAnchor: .center)
        }
    }

    private var preset: String {
        switch kind {
        case .rectangle, .textBox: return "rect"
        case .roundedRectangle: return "roundRect"
        case .ellipse: return "ellipse"
        case .line, .arrow: return "line"
        }
    }

    /// The `xdr:sp` or `xdr:cxnSp` that draws the shape, sized by its anchor.
    func objectXML(id: Int, name: String, description: String?) -> String {
        func solid(_ hex: String?) -> String {
            hex.map { "<a:solidFill><a:srgbClr val=\"\($0)\"/></a:solidFill>" } ?? "<a:noFill/>"
        }
        var properties = "id=\"\(id)\" name=\"\(XMLLite.escape(name))\""
        if let description, !description.isEmpty { properties += " descr=\"\(XMLLite.escape(description))\"" }
        var transform = "<a:xfrm"
        if rotation != 0 { transform += " rot=\"\(Int((rotation * 60_000).rounded()))\"" }
        if flipsHorizontally { transform += " flipH=\"1\"" }
        if flipsVertically { transform += " flipV=\"1\"" }
        transform += "><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/></a:xfrm>"
        var line = "<a:ln w=\"\(Int((outlineWidth * 12_700).rounded()))\">" + solid(outlineHex)
        if kind.isLine {
            line += "<a:headEnd type=\"\(hasArrowAtStart ? "triangle" : "none")\"/>"
            line += "<a:tailEnd type=\"\(hasArrowAtEnd ? "triangle" : "none")\"/>"
        }
        line += "</a:ln>"
        let shapeProperties = "<xdr:spPr>\(transform)<a:prstGeom prst=\"\(preset)\"><a:avLst/></a:prstGeom>"
            + (kind.isLine ? "" : solid(fillHex)) + line + "</xdr:spPr>"
        if kind.isLine {
            return "<xdr:cxnSp macro=\"\"><xdr:nvCxnSpPr><xdr:cNvPr \(properties)/><xdr:cNvCxnSpPr/></xdr:nvCxnSpPr>"
                + shapeProperties + "</xdr:cxnSp>"
        }
        let alignment = ["leading": "l", "center": "ctr", "trailing": "r"][textAlignment.rawValue] ?? "l"
        let anchor = ["top": "t", "center": "ctr", "bottom": "b"][textAnchor.rawValue] ?? "t"
        let run = "sz=\"\(Int((fontSize * 100).rounded()))\""
        let paragraphs = text.components(separatedBy: "\n").map { paragraph -> String in
            let look = "<a:solidFill><a:srgbClr val=\"\(textHex)\"/></a:solidFill>"
            let body = paragraph.isEmpty
                ? "<a:endParaRPr lang=\"en-US\" \(run)>\(look)</a:endParaRPr>"
                : "<a:r><a:rPr lang=\"en-US\" \(run)>\(look)</a:rPr><a:t>\(XMLLite.escape(paragraph))</a:t></a:r>"
            return "<a:p><a:pPr algn=\"\(alignment)\"/>\(body)</a:p>"
        }.joined()
        return "<xdr:sp macro=\"\" textlink=\"\"><xdr:nvSpPr><xdr:cNvPr \(properties)/>"
            + "<xdr:cNvSpPr\(kind == .textBox ? " txBox=\"1\"" : "")/></xdr:nvSpPr>" + shapeProperties
            + "<xdr:txBody><a:bodyPr wrap=\"square\" rtlCol=\"0\" anchor=\"\(anchor)\"/><a:lstStyle/>\(paragraphs)</xdr:txBody>"
            + "</xdr:sp>"
    }
}

extension PreservedDrawingAnchor {
    static let namespaces = [
        "xdr": "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing",
        "a": "http://schemas.openxmlformats.org/drawingml/2006/main",
        "r": "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
    ]
    static let imageRelationshipType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"

    /// An anchor of `anchoring` around `object`, placed at `frame`.
    fileprivate static func anchor(
        _ object: String, anchoring: DrawingAnchoring, frame: CGRect, in sheet: Worksheet,
        clientData: String = "<xdr:clientData/>"
    ) -> (xml: String, placement: ChartPlacement)? {
        let marker = "<xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff>"
        let position: String
        switch anchoring {
        case .twoCell: position = "<xdr:from>\(marker)</xdr:from><xdr:to>\(marker)</xdr:to>"
        case .oneCell: position = "<xdr:from>\(marker)</xdr:from><xdr:ext cx=\"0\" cy=\"0\"/>"
        case .absolute: position = "<xdr:pos x=\"0\" y=\"0\"/><xdr:ext cx=\"0\" cy=\"0\"/>"
        }
        let name = anchoring.elementName
        guard let element = XMLLite.fragment(
            "<xdr:\(name)>\(position)\(object)\(clientData)</xdr:\(name)>", namespaces: namespaces),
              let xml = XMLLite.serialize(element) else { return nil }
        var made = PreservedDrawingAnchor(
            xml: xml, relationships: [], largestShapeID: 0, placement: nil, isChart: false, picture: nil)
        made.place(at: frame, in: sheet)
        guard let placement = made.placement else { return nil }
        return (made.xml, placement)
    }

    /// The object's element in each anchor the fragment holds.
    private static func objects(in root: XMLElement) -> [XMLElement] {
        DrawingReader.anchors(in: root).compactMap { anchor in
            anchor.children.first { DrawingReader.drawingObjects.contains($0.name) }
        }
    }

    private static func properties(of object: XMLElement) -> XMLElement? {
        object.children.first { $0.name.hasPrefix("nv") }?.firstChild(named: "cNvPr")
    }

    private mutating func rewrite(_ change: (XMLElement) -> Bool) -> Bool {
        guard let root = try? XMLLite.parse(Data(xml.utf8)), change(root), let rewritten = XMLLite.serialize(root)
        else { return false }
        xml = rewritten
        return true
    }

    /// How the object follows the cells, as its anchor says.
    public var anchoring: DrawingAnchoring {
        guard let root = try? XMLLite.parse(Data(xml.utf8)), let anchor = DrawingReader.anchors(in: root).first
        else { return .twoCell }
        switch anchor.name {
        case "oneCellAnchor": return .oneCell
        case "absoluteAnchor": return .absolute
        default: return .twoCell
        }
    }

    /// The description read out for the object in place of it.
    public var altText: String {
        guard let root = try? XMLLite.parse(Data(xml.utf8)), let object = Self.objects(in: root).first else { return "" }
        return Self.properties(of: object)?.attribute("descr") ?? ""
    }

    public mutating func setAltText(_ text: String) {
        _ = rewrite { root in
            let found = Self.objects(in: root).compactMap(Self.properties(of:))
            for element in found { element.setAttribute("descr", text.isEmpty ? nil : text) }
            return !found.isEmpty
        }
    }

    /// Whether the object is one whose look, anchoring and turn can be changed:
    /// a picture or a shape drawn here, on its own in its anchor.
    public var isEditable: Bool { (picture != nil || shape != nil) && !xml.contains("AlternateContent") }

    /// Makes the object follow the cells another way, where it is now.
    public mutating func setAnchoring(_ anchoring: DrawingAnchoring, frame: CGRect, in sheet: Worksheet) {
        guard isEditable, anchoring != self.anchoring, let root = try? XMLLite.parse(Data(xml.utf8)),
              let object = Self.objects(in: root).first, let body = XMLLite.serialize(object) else { return }
        // What says whether the object prints and locks goes with it.
        let clientData = object.parent?.firstChild(named: "clientData").flatMap { XMLLite.serialize($0) } ?? "<xdr:clientData/>"
        guard let made = Self.anchor(body, anchoring: anchoring, frame: frame, in: sheet, clientData: clientData)
        else { return }
        xml = made.xml
        placement = made.placement
    }

    /// Degrees clockwise the object is turned about its centre.
    public var rotation: Double { Self.turn(shape?.rotation ?? picture?.rotation ?? 0) }

    /// An angle brought into 0 up to 360.
    public static func turn(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let turned = degrees.truncatingRemainder(dividingBy: 360)
        return turned < 0 ? turned + 360 : turned
    }

    public mutating func setRotation(_ degrees: Double) {
        guard isEditable, Self.turn(degrees) != rotation else { return }
        let turned = Self.turn(degrees)
        let changed = rewrite { root in
            guard let transform = Self.objects(in: root).first?.firstChild(named: "spPr")?.firstChild(named: "xfrm")
            else { return false }
            transform.setAttribute("rot", turned == 0 ? nil : String(Int((turned * 60_000).rounded())))
            return true
        }
        guard changed else { return }
        shape?.rotation = turned
        picture?.rotation = turned
    }

    /// Cuts a fraction of the picture away from each edge.
    public mutating func setCrop(left: Double, top: Double, right: Double, bottom: Double) {
        guard isEditable, var cropped = picture else { return }
        func clamp(_ value: Double) -> Double { min(max(value, 0), 0.95) }
        cropped.cropLeft = clamp(left)
        cropped.cropTop = clamp(top)
        cropped.cropRight = min(clamp(right), 0.95 - cropped.cropLeft)
        cropped.cropBottom = min(clamp(bottom), 0.95 - cropped.cropTop)
        let edges = [("l", cropped.cropLeft), ("t", cropped.cropTop), ("r", cropped.cropRight), ("b", cropped.cropBottom)]
        let changed = rewrite { root in
            guard let fill = Self.objects(in: root).first?.firstChild(named: "blipFill") else { return false }
            if let old = fill.firstChild(named: "srcRect") { fill.removeChild(old) }
            guard edges.contains(where: { $0.1 > 0 }) else { return true }
            let attributes = edges.filter { $0.1 > 0 }
                .map { " \($0.0)=\"\(Int(($0.1 * 100_000).rounded()))\"" }.joined()
            guard let crop = XMLLite.fragment("<a:srcRect\(attributes)/>", namespaces: Self.namespaces) else { return false }
            let after = fill.children.firstIndex { $0.name == "blip" }.map { $0 + 1 } ?? 0
            fill.insertChild(crop, at: after)
            return true
        }
        if changed { picture = cropped }
    }

    /// Makes the shape look as `edited` says, keeping its place, name and description.
    public mutating func setShape(_ edited: DrawingShape) {
        // An untouched shape keeps everything it has that isn't drawn here.
        guard isEditable, let shape, edited != shape else { return }
        let changed = rewrite { root in
            guard let object = Self.objects(in: root).first, let parent = object.parent,
                  let identity = Self.properties(of: object) else { return false }
            let id = identity.attribute("id").flatMap(Int.init) ?? 2
            guard let made = XMLLite.fragment(
                edited.objectXML(id: id, name: identity.attribute("name") ?? "", description: identity.attribute("descr")),
                namespaces: Self.namespaces) else { return false }
            // The new object is sized by the one it replaces.
            if let old = object.firstChild(named: "spPr")?.firstChild(named: "xfrm"),
               let new = made.firstChild(named: "spPr")?.firstChild(named: "xfrm") {
                for name in ["off", "ext"] {
                    guard let from = old.firstChild(named: name), let to = new.firstChild(named: name) else { continue }
                    for key in ["x", "y", "cx", "cy"] { to.setAttribute(key, from.attribute(key)) }
                }
            }
            parent.replaceChild(object, with: made)
            return true
        }
        if changed { self.shape = edited }
    }
}

extension Workbook {
    private func nextShapeID(on sheet: Worksheet) -> Int {
        (sheet.preservedDrawingAnchors.map(\.largestShapeID).max() ?? 1) + 1
    }

    /// Puts a new shape on a sheet. The frame is in sheet points at 100%.
    @discardableResult
    public mutating func addShape(
        _ kind: DrawingShape.Kind, to sheetID: Worksheet.ID, frame: CGRect, anchoring: DrawingAnchoring = .twoCell
    ) -> PreservedDrawingAnchor.ID? {
        guard let index = index(of: sheetID) else { return nil }
        sheets[index].grow(toContain: frame)
        let sheet = sheets[index]
        let id = nextShapeID(on: sheet)
        let shape = DrawingShape.new(kind)
        let name: String
        switch kind {
        case .rectangle: name = "Rectangle"
        case .roundedRectangle: name = "Rounded Rectangle"
        case .ellipse: name = "Oval"
        case .line: name = "Straight Connector"
        case .arrow: name = "Straight Arrow Connector"
        case .textBox: name = "TextBox"
        }
        guard let made = PreservedDrawingAnchor.anchor(
            shape.objectXML(id: id, name: "\(name) \(id - 1)", description: nil),
            anchoring: anchoring, frame: frame, in: sheet) else { return nil }
        let anchor = PreservedDrawingAnchor(
            xml: made.xml, relationships: [], largestShapeID: id, placement: made.placement, isChart: false,
            picture: nil, shape: shape)
        sheets[index].preservedDrawingAnchors.append(anchor)
        return anchor.id
    }

    /// Puts a picture on a sheet, keeping its image in the file. `fileExtension`
    /// says what kind of image the bytes are. The frame is in sheet points at 100%.
    @discardableResult
    public mutating func addPicture(
        _ image: Data, fileExtension: String, to sheetID: Worksheet.ID, frame: CGRect,
        altText: String = "", anchoring: DrawingAnchoring = .twoCell
    ) -> PreservedDrawingAnchor.ID? {
        let kind = fileExtension.lowercased()
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                     "tiff": "image/tiff", "tif": "image/tiff", "bmp": "image/bmp", "heic": "image/heic"]
        guard let index = index(of: sheetID), let type = types[kind], !image.isEmpty else { return nil }
        var number = 1
        while preservedPackage.parts["xl/media/image\(number).\(kind)"] != nil
            || sheets.contains(where: { sheet in
                sheet.preservedDrawingAnchors.contains { $0.picture?.target.hasPrefix("xl/media/image\(number).") == true }
            }) { number += 1 }
        let target = "xl/media/image\(number).\(kind)"
        sheets[index].grow(toContain: frame)
        let sheet = sheets[index]
        let id = nextShapeID(on: sheet)
        let taken = Set(sheet.preservedDrawingAnchors.flatMap { $0.relationships.map(\.id) })
        var relationshipNumber = 1
        while taken.contains("rIdPicture\(relationshipNumber)") { relationshipNumber += 1 }
        let relationshipID = "rIdPicture\(relationshipNumber)"
        var properties = "id=\"\(id)\" name=\"Picture \(id - 1)\""
        if !altText.isEmpty { properties += " descr=\"\(XMLLite.escape(altText))\"" }
        let object = "<xdr:pic><xdr:nvPicPr><xdr:cNvPr \(properties)/><xdr:cNvPicPr><a:picLocks noChangeAspect=\"1\"/>"
            + "</xdr:cNvPicPr></xdr:nvPicPr><xdr:blipFill><a:blip r:embed=\"\(relationshipID)\"/>"
            + "<a:stretch><a:fillRect/></a:stretch></xdr:blipFill><xdr:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/>"
            + "<a:ext cx=\"0\" cy=\"0\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></xdr:spPr></xdr:pic>"
        guard let made = PreservedDrawingAnchor.anchor(object, anchoring: anchoring, frame: frame, in: sheet)
        else { return nil }
        preservedPackage.parts[target] = image
        preservedPackage.contentTypeDefaults[kind] = type
        let anchor = PreservedDrawingAnchor(
            xml: made.xml,
            relationships: [PreservedDrawingRelationship(
                id: relationshipID, type: PreservedDrawingAnchor.imageRelationshipType, target: target, isExternal: false)],
            largestShapeID: id, placement: made.placement, isChart: false, picture: DrawingPicture(target: target),
            locks: DrawingLocks(noMove: false, noResize: false, noChangeAspect: true))
        sheets[index].preservedDrawingAnchors.append(anchor)
        return anchor.id
    }
}
