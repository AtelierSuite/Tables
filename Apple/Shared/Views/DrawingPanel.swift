import SwiftUI
import TablesEngine

/// What the format panel changes about a picture or shape.
struct DrawingEdit {
    var shape: DrawingShape?
    var cropLeft = 0.0
    var cropTop = 0.0
    var cropRight = 0.0
    var cropBottom = 0.0
    var rotation = 0.0
    var altText = ""
    var anchoring = DrawingAnchoring.twoCell

    init(_ anchor: PreservedDrawingAnchor) {
        shape = anchor.shape
        if let picture = anchor.picture {
            cropLeft = max(0, picture.cropLeft)
            cropTop = max(0, picture.cropTop)
            cropRight = max(0, picture.cropRight)
            cropBottom = max(0, picture.cropBottom)
        }
        rotation = min(359, anchor.rotation.rounded())
        altText = anchor.altText
        anchoring = anchor.anchoring
    }
}

/// A picture's crop, or a shape's fill, outline and text, with the turn,
/// description and anchoring both have. Handed back whole on Done, so the
/// edit is one undo step.
struct DrawingPanel: View {
    /// Called with the edit on Done, and with `nil` on Cancel.
    let finish: (DrawingEdit?) -> Void
    private let isPicture: Bool
    /// The turn the object came with, kept exactly unless the slider moves.
    private let turn: (shown: Double, shape: Double?, object: Double)
    @State private var edit: DrawingEdit

    init(anchor: PreservedDrawingAnchor, finish: @escaping (DrawingEdit?) -> Void) {
        self.finish = finish
        isPicture = anchor.picture != nil
        let edit = DrawingEdit(anchor)
        turn = (edit.rotation, anchor.shape?.rotation, anchor.rotation)
        _edit = State(initialValue: edit)
    }

    private var result: DrawingEdit {
        var result = edit
        if var shape = result.shape {
            if shape.kind.isLine { shape.kind = shape.hasArrowAtStart || shape.hasArrowAtEnd ? .arrow : .line }
            shape.rotation = result.rotation == turn.shown ? turn.shape ?? result.rotation : result.rotation
            result.shape = shape
        }
        if result.rotation == turn.shown { result.rotation = turn.object }
        return result
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            form.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("PageSetup.Cancel", role: .cancel) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("PageSetup.Done") { finish(result) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("objectDone")
            }
            .padding(12)
        }
        .frame(width: 420, height: 580)
        #else
        form
            .navigationTitle("Object.Title")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { finish(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { finish(result) }
                        .accessibilityIdentifier("objectDone")
                }
            }
        #endif
    }

    private var form: some View {
        Form {
            if edit.shape != nil { shapeSections }
            if isPicture {
                Section("Object.Crop") {
                    crop("Object.Crop.Left", \.cropLeft)
                    crop("Object.Crop.Top", \.cropTop)
                    crop("Object.Crop.Right", \.cropRight)
                    crop("Object.Crop.Bottom", \.cropBottom)
                }
            }
            Section {
                LabeledContent("Object.Rotation") {
                    HStack {
                        Slider(value: $edit.rotation, in: 0...359, step: 1)
                            .accessibilityIdentifier("objectRotation")
                        Text(verbatim: "\(Int(edit.rotation))°").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Picker("Object.Anchoring", selection: $edit.anchoring) {
                    Text("Object.Anchoring.TwoCell").tag(DrawingAnchoring.twoCell)
                    Text("Object.Anchoring.OneCell").tag(DrawingAnchoring.oneCell)
                    Text("Object.Anchoring.Absolute").tag(DrawingAnchoring.absolute)
                }
                .accessibilityIdentifier("objectAnchoring")
            }
            Section {
                TextField("Object.AltText", text: $edit.altText, axis: .vertical)
                    .lineLimit(2...4)
                    .accessibilityIdentifier("objectAltText")
            } header: {
                Text("Object.AltText")
            } footer: {
                Text("Object.AltText.Footer")
            }
        }
    }

    private func crop(_ label: LocalizedStringKey, _ edge: WritableKeyPath<DrawingEdit, Double>) -> some View {
        LabeledContent(label) {
            HStack {
                Slider(value: Binding(get: { edit[keyPath: edge] }, set: { edit[keyPath: edge] = $0 }), in: 0...0.45)
                Text(edit[keyPath: edge], format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }

    private func shape<Value>(_ keyPath: WritableKeyPath<DrawingShape, Value>, default fallback: Value) -> Binding<Value> {
        Binding(get: { edit.shape?[keyPath: keyPath] ?? fallback }, set: { edit.shape?[keyPath: keyPath] = $0 })
    }

    /// A colour that can also be off, as a fill or an outline can.
    private func color(
        _ label: LocalizedStringKey, _ keyPath: WritableKeyPath<DrawingShape, String?>, fallback: String
    ) -> some View {
        let hex = edit.shape?[keyPath: keyPath]
        return Group {
            Toggle(label, isOn: Binding(
                get: { hex != nil }, set: { edit.shape?[keyPath: keyPath] = $0 ? fallback : nil }))
            if let hex {
                ColorPicker("Object.Color", selection: Binding(
                    get: { Color(argbHex: "FF" + hex) ?? .gray },
                    set: { edit.shape?[keyPath: keyPath] = $0.argbHex.map { String($0.suffix(6)) } ?? fallback }
                ), supportsOpacity: false)
            }
        }
    }

    @ViewBuilder
    private var shapeSections: some View {
        let isLine = edit.shape?.kind.isLine ?? false
        if !isLine {
            Section { color("Object.Fill", \.fillHex, fallback: "4472C4") }
        }
        Section {
            color(isLine ? "Object.Line" : "Object.Outline", \.outlineHex, fallback: "2F528F")
            if edit.shape?.outlineHex != nil {
                Stepper(value: shape(\.outlineWidth, default: 1), in: 0.25...12, step: 0.25) {
                    LabeledContent("Object.OutlineWidth") {
                        Text(verbatim: "\((edit.shape?.outlineWidth ?? 1).formatted()) pt").monospacedDigit()
                    }
                }
            }
            if isLine {
                Toggle("Object.ArrowStart", isOn: shape(\.hasArrowAtStart, default: false))
                Toggle("Object.ArrowEnd", isOn: shape(\.hasArrowAtEnd, default: false))
            }
        }
        if !isLine {
            Section("Object.Text") {
                TextField("Object.Text", text: shape(\.text, default: ""), axis: .vertical)
                    .lineLimit(2...6)
                    .accessibilityIdentifier("objectText")
                ColorPicker("Object.TextColor", selection: Binding(
                    get: { Color(argbHex: "FF" + (edit.shape?.textHex ?? "000000")) ?? .black },
                    set: { edit.shape?.textHex = $0.argbHex.map { String($0.suffix(6)) } ?? "000000" }
                ), supportsOpacity: false)
                Stepper(value: shape(\.fontSize, default: 11), in: 6...96, step: 1) {
                    LabeledContent("Object.FontSize") {
                        Text(verbatim: "\(Int(edit.shape?.fontSize ?? 11)) pt").monospacedDigit()
                    }
                }
                Picker("Object.Align", selection: shape(\.textAlignment, default: .leading)) {
                    Image(systemName: "text.alignleft").tag(DrawingShape.TextAlignment.leading)
                        .accessibilityLabel("Object.Align.Leading")
                    Image(systemName: "text.aligncenter").tag(DrawingShape.TextAlignment.center)
                        .accessibilityLabel("Object.Align.Center")
                    Image(systemName: "text.alignright").tag(DrawingShape.TextAlignment.trailing)
                        .accessibilityLabel("Object.Align.Trailing")
                }
                .pickerStyle(.segmented)
                Picker("Object.VerticalAlign", selection: shape(\.textAnchor, default: .top)) {
                    Text("Object.Anchor.Top").tag(DrawingShape.TextAnchor.top)
                    Text("Object.Anchor.Middle").tag(DrawingShape.TextAnchor.center)
                    Text("Object.Anchor.Bottom").tag(DrawingShape.TextAnchor.bottom)
                }
            }
        }
    }
}
