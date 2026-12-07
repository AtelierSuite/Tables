import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

@Suite("Drawing builder")
struct DrawingBuilderTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private let frame = CGRect(x: 120, y: 60, width: 200, height: 100)

    private func reopened(_ workbook: Workbook) throws -> Workbook {
        try XLSXReader.workbook(from: XLSXWriter.data(from: workbook))
    }

    @Test("A new shape of every kind is read back as it was made", arguments: DrawingShape.Kind.allCases)
    func newShape(kind: DrawingShape.Kind) throws {
        var workbook = Workbook()
        let sheetID = workbook.sheets[0].id
        let added = workbook.addShape(kind, to: sheetID, frame: frame)
        let id = try #require(added)
        let made = try #require(workbook.sheets[0].preservedDrawingAnchors.first { $0.id == id })
        #expect(made.shape == DrawingShape.new(kind))
        let back = try #require(try reopened(workbook).sheets[0].preservedDrawingAnchors.first)
        #expect(back.shape == made.shape)
        #expect(back.placement == made.placement)
        #expect(back.isEditable)
    }

    @Test("An edited shape keeps its fill, outline, text and turn through a save")
    func editedShape() throws {
        var workbook = Workbook()
        let added = workbook.addShape(.roundedRectangle, to: workbook.sheets[0].id, frame: frame)
        let id = try #require(added)
        let index = try #require(workbook.sheets[0].preservedDrawingAnchors.firstIndex { $0.id == id })
        var shape = try #require(workbook.sheets[0].preservedDrawingAnchors[index].shape)
        shape.fillHex = nil
        shape.outlineHex = "C00000"
        shape.outlineWidth = 2.25
        shape.text = "Total <1>\n\nSecond & last"
        shape.textHex = "112233"
        shape.fontSize = 14
        shape.textAlignment = .trailing
        shape.textAnchor = .bottom
        workbook.sheets[0].preservedDrawingAnchors[index].setShape(shape)
        workbook.sheets[0].preservedDrawingAnchors[index].setRotation(45)
        workbook.sheets[0].preservedDrawingAnchors[index].setAltText("A \"quoted\" total")
        shape.rotation = 45
        let back = try #require(try reopened(workbook).sheets[0].preservedDrawingAnchors.first)
        #expect(back.shape == shape)
        #expect(back.altText == "A \"quoted\" total")
        #expect(back.rotation == 45)
    }

    @Test("A crop or turn past what its slider shows is shown within it, and kept as it was unless moved")
    func editOutsideSliders() throws {
        #expect(DrawingEdit.turn(-30) == 330)
        #expect(DrawingEdit.turn(725.4) == 5)
        #expect(DrawingEdit.turn(359.6) == 0)
        #expect(DrawingEdit.turn(.nan) == 0)
        #expect(DrawingEdit.crop(0.8) == 0.45)
        #expect(DrawingEdit.crop(-0.2) == 0)
        #expect(DrawingEdit.crop(.infinity) == 0)

        var workbook = Workbook()
        let added = workbook.addPicture(Self.png, fileExtension: "png", to: workbook.sheets[0].id, frame: frame, altText: "")
        let id = try #require(added)
        let index = try #require(workbook.sheets[0].preservedDrawingAnchors.firstIndex { $0.id == id })
        workbook.sheets[0].preservedDrawingAnchors[index].setCrop(left: 0.6, top: 0.1, right: 0, bottom: 0)
        workbook.sheets[0].preservedDrawingAnchors[index].setRotation(-30)
        let anchor = workbook.sheets[0].preservedDrawingAnchors[index]
        let stored = try #require(anchor.picture)

        var edit = DrawingEdit(anchor)
        #expect((0...359).contains(edit.rotation))
        #expect(edit.cropLeft == 0.45)
        let untouched = edit.keepingUntouched(of: anchor)
        #expect(untouched.cropLeft == stored.cropLeft)
        #expect(untouched.rotation == anchor.rotation)
        edit.cropLeft = 0.3
        edit.rotation = 90
        let moved = edit.keepingUntouched(of: anchor)
        #expect(moved.cropLeft == 0.3)
        #expect(moved.cropTop == stored.cropTop)
        #expect(moved.rotation == 90)
    }

    @Test("A new picture keeps its image, description, crop and turn through a save")
    func newPicture() throws {
        var workbook = Workbook()
        let added = workbook.addPicture(
            Self.png, fileExtension: "PNG", to: workbook.sheets[0].id, frame: frame, altText: "Logo")
        let id = try #require(added)
        let index = try #require(workbook.sheets[0].preservedDrawingAnchors.firstIndex { $0.id == id })
        workbook.sheets[0].preservedDrawingAnchors[index].setCrop(left: 0.1, top: 0.2, right: 0, bottom: 0.25)
        workbook.sheets[0].preservedDrawingAnchors[index].setRotation(90)
        let saved = try reopened(workbook)
        let back = try #require(saved.sheets[0].preservedDrawingAnchors.first)
        let picture = try #require(back.picture)
        #expect(saved.preservedPackage.parts[picture.target] == Self.png)
        #expect(back.altText == "Logo")
        #expect(abs(picture.cropLeft - 0.1) < 0.0001)
        #expect(abs(picture.cropTop - 0.2) < 0.0001)
        #expect(picture.cropRight == 0)
        #expect(abs(picture.cropBottom - 0.25) < 0.0001)
        #expect(picture.rotation == 90)
        #expect(back.locks.noChangeAspect)
    }

    @Test("Two pictures on one sheet keep their own images")
    func twoPictures() throws {
        var workbook = Workbook()
        let sheetID = workbook.sheets[0].id
        let other = Data([0xFF, 0xD8, 0xFF, 9, 9])
        let first = workbook.addPicture(Self.png, fileExtension: "png", to: sheetID, frame: frame)
        let second = workbook.addPicture(other, fileExtension: "jpeg", to: sheetID, frame: frame)
        let empty = workbook.addPicture(Data(), fileExtension: "png", to: sheetID, frame: frame)
        let unknown = workbook.addPicture(other, fileExtension: "exe", to: sheetID, frame: frame)
        #expect(first != nil && second != nil)
        #expect(empty == nil && unknown == nil)
        let saved = try reopened(workbook)
        let targets = saved.sheets[0].preservedDrawingAnchors.compactMap(\.picture?.target)
        #expect(targets.count == 2)
        #expect(Set(targets).count == 2)
        #expect(targets.map { saved.preservedPackage.parts[$0] } == [Self.png, other])
    }

    @Test("An object can be anchored to two cells, one cell or the page", arguments: DrawingAnchoring.allCases)
    func anchoring(_ anchoring: DrawingAnchoring) throws {
        var workbook = Workbook()
        let sheetID = workbook.sheets[0].id
        let added = workbook.addShape(.ellipse, to: sheetID, frame: frame, anchoring: anchoring)
        let id = try #require(added)
        let index = try #require(workbook.sheets[0].preservedDrawingAnchors.firstIndex { $0.id == id })
        #expect(workbook.sheets[0].preservedDrawingAnchors[index].anchoring == anchoring)
        let back = try #require(try reopened(workbook).sheets[0].preservedDrawingAnchors.first)
        #expect(back.anchoring == anchoring)
        #expect(back.placement == workbook.sheets[0].preservedDrawingAnchors[index].placement)

        for other in DrawingAnchoring.allCases where other != anchoring {
            var changed = workbook
            changed.sheets[0].preservedDrawingAnchors[index].setAnchoring(other, frame: frame, in: changed.sheets[0])
            let again = try #require(try reopened(changed).sheets[0].preservedDrawingAnchors.first)
            #expect(again.anchoring == other)
            #expect(again.shape == DrawingShape.new(.ellipse))
        }
    }
}
