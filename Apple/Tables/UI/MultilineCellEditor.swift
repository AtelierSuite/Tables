import SwiftUI
import UIKit

/// The editor for a cell whose text runs over several lines. Return still
/// finishes the edit; Option-Return breaks the line.
struct MultilineCellEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var font: UIFont
    var accessibilityIdentifier: String
    var maximumLines = 6
    /// True while the single-line field is taking over, when losing the caret is not the edit ending.
    var isBeingReplaced: () -> Bool
    var onTab: ((_ backwards: Bool) -> Void)?
    var onSubmit: () -> Void

    func makeUIView(context: Context) -> LineBreakTextView {
        let view = LineBreakTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .done
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: LineBreakTextView, context: Context) {
        context.coordinator.parent = self
        view.onTab = onTab
        view.accessibilityIdentifier = accessibilityIdentifier
        if view.font != font { view.font = font }
        if view.text != text {
            view.text = text
            let end = view.text.utf16.count
            let caret = context.transaction[LineBreakCaret.self] ?? end
            view.selectedRange = NSRange(location: min(caret, end), length: 0)
        }
        if isFocused != view.isFirstResponder {
            DispatchQueue.main.async {
                let wanted = context.coordinator.parent.isFocused
                if wanted, !view.isFirstResponder {
                    view.becomeFirstResponder()
                } else if !wanted, view.isFirstResponder {
                    view.resignFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: LineBreakTextView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: Self.height(for: text, font: font, maximumLines: maximumLines))
    }

    /// The height that shows every line of `text`, up to `maximumLines` of them.
    static func height(for text: String, font: UIFont, maximumLines: Int = 6) -> CGFloat {
        let lines = text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return ceil(font.lineHeight * CGFloat(min(max(lines, 1), maximumLines)))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MultilineCellEditor

        init(parent: MultilineCellEditor) {
            self.parent = parent
        }

        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", (view as? LineBreakTextView)?.isBreakingLine != true else { return true }
            parent.onSubmit()
            return false
        }

        func textViewDidBeginEditing(_ view: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_: UITextView) {
            if parent.isFocused, !parent.isBeingReplaced() { parent.isFocused = false }
        }
    }
}

final class LineBreakTextView: UITextView {
    var onTab: ((_ backwards: Bool) -> Void)?
    private(set) var isBreakingLine = false

    override var keyCommands: [UIKeyCommand]? {
        var commands = [UIKeyCommand(input: "\r", modifierFlags: .alternate, action: #selector(breakLine))]
        if onTab != nil {
            commands += [
                UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tabForward)),
                UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(tabBackward)),
            ]
        }
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands + (super.keyCommands ?? [])
    }

    @objc private func tabForward() { onTab?(false) }
    @objc private func tabBackward() { onTab?(true) }

    @objc func breakLine() {
        isBreakingLine = true
        insertText("\n")
        isBreakingLine = false
    }
}
