import SwiftUI
import TablesEngine

/// The likely mistakes on the sheet, each with a way to put it right or set it aside.
struct ErrorCheckingPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState
    /// Called once the marks on the grid have changed, where the grid is not drawn by SwiftUI.
    var marksChanged: () -> Void = {}

    private var sheet: Worksheet { state.activeSheet(in: workbook) }

    var body: some View {
        let problems = state.problems(on: sheet)
        Form {
            if problems.isEmpty {
                Section {
                    Text("Audit.NoProblems").foregroundStyle(.secondary)
                        .accessibilityIdentifier("errorChecking.none")
                }
            }
            ForEach(problems, id: \.self) { problem in
                Section {
                    Button {
                        state.select(problem.address, in: sheet)
                        state.scrollTarget = problem.address
                    } label: {
                        LabeledContent(problem.address.a1, value: problem.kind.title)
                            .foregroundStyle(.primary)
                    }
                    Button(problem.kind.fixTitle) { state.fix(problem, in: &workbook) }
                        .accessibilityIdentifier("errorChecking.fix")
                    Button("Audit.Ignore") { state.ignore(problem, in: workbook) }
                        .accessibilityIdentifier("errorChecking.ignore")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { state.checkForProblems(in: workbook) }
        .onChange(of: state.activeSheetID) { state.checkForProblems(in: workbook) }
        .onChange(of: workbook) { state.checkForProblems(in: workbook) }
        .onChange(of: state.auditProblems) { marksChanged() }
        .onDisappear {
            state.stopCheckingForProblems()
            marksChanged()
        }
    }
}

/// The selected formula worked out a piece at a time.
struct EvaluateFormulaPanel: View {
    @Binding var workbook: Workbook
    @Bindable var state: EditorState

    @State private var steps: [String] = []
    @State private var shown = 1

    var body: some View {
        Form {
            if steps.isEmpty {
                Section {
                    Text("Audit.Evaluate.NoFormula").foregroundStyle(.secondary)
                }
            } else {
                Section(state.selectedAddress.a1) {
                    ForEach(Array(steps.prefix(shown).enumerated()), id: \.offset) { index, step in
                        Text(verbatim: step)
                            .font(.body.monospaced())
                            .foregroundStyle(index == shown - 1 ? .primary : .secondary)
                            .textSelection(.enabled)
                    }
                }
                Section {
                    Button("Audit.Evaluate.Step") { shown = min(shown + 1, steps.count) }
                        .disabled(shown >= steps.count)
                        .accessibilityIdentifier("evaluate.step")
                    Button("Audit.Evaluate.Restart") { shown = 1 }
                        .disabled(shown <= 1)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: state.selection) { load() }
    }

    private func load() {
        steps = state.evaluationSteps(in: workbook) ?? []
        shown = 1
    }
}

/// The trace arrows and error marks drawn over the cells of a sheet.
struct AuditOverlay: View {
    let metrics: SheetMetrics
    let arrows: [TraceArrow]
    let problems: [FormulaProblem]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(problems, id: \.self) { problem in
                let frame = metrics.frame(for: problem.address)
                let side = min(7 * metrics.zoom, frame.width, frame.height)
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: side, y: 0))
                    path.addLine(to: CGPoint(x: 0, y: side))
                    path.closeSubpath()
                }
                .fill(Color.green)
                .frame(width: side, height: side)
                .offset(x: frame.minX, y: frame.minY)
            }
            ForEach(arrows, id: \.self) { arrow in
                let shape = AuditArrow(arrow: arrow, metrics: metrics)
                let box = shape.box
                shape.path
                    .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: box.width, height: box.height, alignment: .topLeading)
                    .offset(x: box.minX, y: box.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One trace arrow's lines: a box round a range it starts from, a dot where
/// it starts and a head where it ends.
struct AuditArrow {
    let start: CGPoint
    let end: CGPoint
    let outline: CGRect?

    init(arrow: TraceArrow, metrics: SheetMetrics) {
        let from = arrow.from.normalized
        let first = metrics.frame(for: from.start)
        let target = metrics.frame(for: arrow.to)
        start = CGPoint(x: first.midX, y: first.midY)
        end = CGPoint(x: target.midX, y: target.midY)
        outline = from.start == from.end ? nil : metrics.frame(for: from)
    }

    /// Everything the arrow draws, in the sheet's coordinates.
    var bounds: CGRect {
        var box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        if let outline { box = box.union(outline) }
        return box.insetBy(dx: -8, dy: -8)
    }

    var box: CGRect { bounds }

    /// The lines, measured from the corner of `bounds`.
    var path: Path {
        var path = Path()
        let origin = bounds.origin
        func point(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }
        if let outline { path.addRect(outline.offsetBy(dx: -origin.x, dy: -origin.y)) }
        let from = point(start), to = point(end)
        path.addEllipse(in: CGRect(x: from.x - 2, y: from.y - 2, width: 4, height: 4))
        path.move(to: from)
        path.addLine(to: to)
        let angle = atan2(to.y - from.y, to.x - from.x)
        for side in [-1.0, 1.0] {
            path.move(to: to)
            path.addLine(to: CGPoint(x: to.x - 8 * cos(angle + side * 0.45), y: to.y - 8 * sin(angle + side * 0.45)))
        }
        return path
    }
}
