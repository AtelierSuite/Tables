import PhotosUI
import SwiftUI
import TablesEngine

/// The format panel for a picture or shape, as a sheet over the workbook.
struct DrawingEditor: ViewModifier {
    @Binding var workbook: Workbook
    let state: EditorState

    private var anchor: PreservedDrawingAnchor? {
        guard let id = state.editingDrawing else { return nil }
        return state.activeSheet(in: workbook).preservedDrawingAnchors.first { $0.id == id }
    }

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { state.editingDrawing != nil }, set: { if !$0 { state.editingDrawing = nil } }
        )) {
            if let anchor {
                NavigationStack {
                    DrawingPanel(anchor: anchor) { edit in
                        state.finishEditingDrawing(edit, in: &workbook)
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationContentInteraction(.scrolls)
            }
        }
    }
}

/// Puts a picture from Photos or Files, or a new shape, on the sheet.
struct InsertObjectMenu: View {
    @Binding var workbook: Workbook
    let state: EditorState

    @State private var isPickingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var isImportingFile = false

    var body: some View {
        Menu {
            Section {
                Button("Object.Insert.Photo", systemImage: "photo.on.rectangle") { isPickingPhoto = true }
                Button("Object.Insert.File", systemImage: "folder") { isImportingFile = true }
            }
            Section {
                ForEach(DrawingShape.Kind.allCases, id: \.self) { kind in
                    Button(kind.label, systemImage: kind.symbolName) { state.insertShape(kind, in: &workbook) }
                }
            }
        } label: {
            Image(systemName: "photo.badge.plus")
                .font(.system(size: 17))
                .frame(width: 44, height: 44)
                .foregroundStyle(Color.primary)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("insertObject")
        .accessibilityLabel("Object.Insert")
        .photosPicker(isPresented: $isPickingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, picked in
            guard let picked else { return }
            photo = nil
            Task {
                let data = try? await picked.loadTransferable(type: Data.self)
                state.insertPicture(data ?? Data(), in: &workbook)
            }
        }
        .fileImporter(isPresented: $isImportingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            state.insertPicture((try? Data(contentsOf: url)) ?? Data(), in: &workbook)
        }
    }
}
