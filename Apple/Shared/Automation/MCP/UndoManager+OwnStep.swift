import Foundation

extension UndoManager {
    /// Makes a change as an undo step of its own, or throws without making it while another step is open.
    func asOwnStep(_ change: () -> Void) throws {
        guard groupingLevel == 0 else { throw MCPTools.StepUnfinished() }
        let closesWithEvent = groupsByEvent
        groupsByEvent = false
        beginUndoGrouping()
        change()
        endUndoGrouping()
        groupsByEvent = closesWithEvent
    }
}
