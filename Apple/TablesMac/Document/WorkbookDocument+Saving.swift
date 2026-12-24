import AppKit

/// Saving and printing straight after a change.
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
    /// to wait for that, as saving does, would hang.
    private func whenIdle(_ work: @escaping @MainActor () -> Void) {
        performActivity(withSynchronousWaiting: false) { done in
            done()
            MainActor.assumeIsolated(work)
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
