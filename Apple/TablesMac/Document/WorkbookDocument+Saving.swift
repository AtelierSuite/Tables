import AppKit

/// Saving, closing and printing straight after a change.
extension WorkbookDocument {
    /// Enters what is still being typed as a finished undo step, since one made or ended during a save can hang AppKit.
    private func finishTyping() {
        guard state.editingAddress != nil else { return }
        endsStepAtOnce = true
        defer { endsStepAtOnce = false }
        if let window = windowControllers.first as? WorkbookWindowController {
            window.workbookViewController.grid.commitEditing(then: nil)
        } else {
            edit { state.commitEditing(in: &$0, then: nil) }
        }
    }

    /// After a document's first change AppKit checks its file for a moment, which needs the main thread, so blocking it
    /// to wait for that, as saving and quitting do, would hang.
    private func whenIdle(_ work: @escaping @MainActor () -> Void) {
        performActivity(withSynchronousWaiting: false) { done in
            done()
            MainActor.assumeIsolated(work)
        }
    }

    /// Waits for the same without blocking the main thread, unless a sheet has to be answered first.
    func waitUntilIdle() {
        var isIdle = false
        whenIdle { isIdle = true }
        while !isIdle, windowForSheet?.attachedSheet == nil {
            RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.02))
        }
    }

    private func finishTypingThen(_ work: @escaping @MainActor () -> Void) {
        finishTyping()
        whenIdle(work)
    }

    override func save(_ sender: Any?) { finishTypingThen { super.save(sender) } }
    override func saveAs(_ sender: Any?) { finishTypingThen { super.saveAs(sender) } }
    override func duplicate(_ sender: Any?) { finishTypingThen { super.duplicate(sender) } }
    override func move(_ sender: Any?) { finishTypingThen { super.move(sender) } }
    override func revertToSaved(_ sender: Any?) { finishTypingThen { super.revertToSaved(sender) } }
    override func printDocument(_ sender: Any?) { finishTypingThen { super.printDocument(sender) } }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        isChangeUnmarked = false
    }

    /// Marks the document as edited for all that was done in it, so AppKit doesn't close it unsaved. False if the cell
    /// doesn't take what was typed, which a sheet is then asking about.
    func markLastChange() -> Bool {
        if state.editingAddress != nil {
            finishTyping()
            guard windowForSheet?.attachedSheet == nil else { return false }
        }
        endStep()
        if isChangeUnmarked { updateChangeCount(.changeDone) }
        return true
    }

    /// AppKit undoes a step still open when it closes a document. The undo manager has one to end after the event all
    /// the same, so a stand-in takes its place until then.
    private func endStep() {
        guard isChangeUnmarked, let undoManager, undoManager.groupingLevel == 1 else { return }
        undoManager.endUndoGrouping()
        undoManager.beginUndoGrouping()
        let standIn = StepStandIn()
        undoManager.registerUndo(withTarget: standIn) { _ in }
        removeWhenStepEnds(standIn, from: undoManager)
    }

    private func removeWhenStepEnds(_ standIn: StepStandIn, from undoManager: UndoManager) {
        RunLoop.main.perform { [self] in
            MainActor.assumeIsolated {
                guard undoManager.groupingLevel == 0 else { return removeWhenStepEnds(standIn, from: undoManager) }
                undoManager.removeAllActions(withTarget: standIn)
            }
        }
    }

    override func canClose(
        withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        guard markLastChange() else {
            guard let selector, let delegate = delegate as? NSObject else { return }
            typealias Reply = @convention(c) (NSObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            let reply = unsafeBitCast(delegate.method(for: selector), to: Reply.self)
            return reply(delegate, selector, self, false, contextInfo)
        }
        nonisolated(unsafe) let (delegate, contextInfo) = (delegate, contextInfo)
        whenIdle { super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo) }
    }

    /// Saves an assistant's changes, in turn with whatever else is saving the document.
    func saveInTurn() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            performActivity(withSynchronousWaiting: false) { [self] done in
                nonisolated(unsafe) let done = done
                MainActor.assumeIsolated {
                    // AppKit marks a change a moment after it is made, so this is known only now.
                    guard isDocumentEdited, let fileURL, let fileType else {
                        done()
                        return continuation.resume()
                    }
                    save(to: fileURL, ofType: fileType, for: .saveOperation) { error in
                        done()
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                }
            }
        }
    }
}

private final class StepStandIn: Sendable {}
