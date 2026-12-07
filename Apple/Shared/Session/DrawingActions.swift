import SwiftUI
import TablesEngine

/// Everything the UI does to the pictures and other objects kept from the
/// file, alongside what `ChartActions` does to charts.
extension EditorState {
    /// Where the selected object lives: its sheet's index and its own.
    func selectedDrawingLocation(in workbook: Workbook) -> (sheet: Int, drawing: Int)? {
        guard let selectedDrawingID else { return nil }
        let sheetIndex = activeIndex(in: workbook)
        guard let drawingIndex = workbook.sheets[sheetIndex].preservedDrawingAnchors
            .firstIndex(where: { $0.id == selectedDrawingID }) else { return nil }
        return (sheetIndex, drawingIndex)
    }

    /// Picks an object out, letting go of any chart: one thing on the sheet
    /// is selected at a time.
    func selectDrawing(_ id: PreservedDrawingAnchor.ID?) {
        if id != nil {
            if editingAddress != nil { cancelEditing() }
            selectedChartID = nil
            if presentedPanel == .chart { presentedPanel = nil }
        }
        selectedDrawingID = id
    }

    /// Repositions an object on the active sheet. The frame is in sheet
    /// points at 100% zoom.
    func moveDrawing(_ id: PreservedDrawingAnchor.ID, to frame: CGRect, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        guard let drawingIndex = workbook.sheets[index].preservedDrawingAnchors.firstIndex(where: { $0.id == id })
        else { return }
        let clamped = CGRect(
            x: max(0, frame.minX), y: max(0, frame.minY),
            width: max(1, frame.width), height: max(1, frame.height)
        )
        workbook.sheets[index].grow(toContain: clamped)
        let sheet = workbook.sheets[index]
        workbook.sheets[index].preservedDrawingAnchors[drawingIndex].place(at: clamped, in: sheet)
        refreshMetrics(in: workbook)
    }

    /// In the middle of what is on screen, in sheet points at 100% zoom.
    private func frameForNewObject(of size: CGSize) -> CGRect {
        let visible = CGRect(
            x: scrollOffset.x / zoom, y: scrollOffset.y / zoom,
            width: max(size.width + 24, (viewportSize.width - 60) / zoom),
            height: max(size.height + 24, (viewportSize.height - 40) / zoom)
        )
        return CGRect(
            x: max(visible.minX + 12, visible.midX - size.width / 2),
            y: max(visible.minY + 12, visible.midY - size.height / 2),
            width: size.width, height: size.height
        )
    }

    private func fitted(_ size: CGSize) -> CGSize {
        let room = min(320, max(120, (viewportSize.width - 60) / zoom - 24))
        let scale = min(1, room / max(size.width, size.height, 1))
        return CGSize(width: max(12, size.width * scale), height: max(12, size.height * scale))
    }

    func insertShape(_ kind: DrawingShape.Kind, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        guard !workbook.sheets[index].isChartSheet else { return }
        if editingAddress != nil { commitEditing(in: &workbook, then: nil) }
        let size = fitted(kind.isLine ? CGSize(width: 160, height: 80) : CGSize(width: 180, height: 110))
        guard let id = workbook.addShape(kind, to: workbook.sheets[index].id, frame: frameForNewObject(of: size))
        else { return }
        refreshMetrics(in: workbook)
        selectDrawing(id)
    }

    func insertPicture(_ data: Data, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        guard !workbook.sheets[index].isChartSheet else { return }
        if editingAddress != nil { commitEditing(in: &workbook, then: nil) }
        guard let picture = PictureImport.prepare(data),
              let id = workbook.addPicture(
                picture.data, fileExtension: picture.fileExtension, to: workbook.sheets[index].id,
                frame: frameForNewObject(of: fitted(picture.size)))
        else {
            errorMessage = String(localized: "Error.Picture.Unreadable")
            return
        }
        refreshMetrics(in: workbook)
        selectDrawing(id)
    }

    /// Shows the format panel for the selected picture or shape.
    func beginEditingDrawing(in workbook: Workbook) {
        guard let location = selectedDrawingLocation(in: workbook),
              workbook.sheets[location.sheet].preservedDrawingAnchors[location.drawing].isEditable else { return }
        editingDrawing = selectedDrawingID
    }

    func finishEditingDrawing(_ edit: DrawingEdit?, in workbook: inout Workbook) {
        defer { editingDrawing = nil }
        guard let edit, let id = editingDrawing else { return }
        let index = activeIndex(in: workbook)
        guard let drawing = workbook.sheets[index].preservedDrawingAnchors.firstIndex(where: { $0.id == id })
        else { return }
        let sheet = workbook.sheets[index]
        var anchor = sheet.preservedDrawingAnchors[drawing]
        if let shape = edit.shape { anchor.setShape(shape) }
        if anchor.picture != nil {
            anchor.setCrop(left: edit.cropLeft, top: edit.cropTop, right: edit.cropRight, bottom: edit.cropBottom)
        }
        anchor.setRotation(edit.rotation)
        anchor.setAltText(edit.altText)
        if let frame = anchor.placement?.frame(in: SheetMetrics(sheet: sheet)) {
            anchor.setAnchoring(edit.anchoring, frame: frame, in: sheet)
        }
        workbook.sheets[index].preservedDrawingAnchors[drawing] = anchor
    }

    func deleteSelectedDrawing(in workbook: inout Workbook) {
        guard let location = selectedDrawingLocation(in: workbook) else { return }
        workbook.sheets[location.sheet].preservedDrawingAnchors.remove(at: location.drawing)
        selectedDrawingID = nil
    }
}
