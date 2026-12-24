import AppKit

/// Whether workbooks turn dark with the system, as set in Settings.
@MainActor
enum DocumentAppearance {
    static let key = "ShowsDocumentsInDarkMode"
    static let didChange = Notification.Name("DocumentAppearanceDidChange")

    static var showsDarkMode: Bool {
        get { UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// What the views showing a workbook's content are drawn in; nil follows the system.
    static var canvas: NSAppearance? { showsDarkMode ? nil : NSAppearance(named: .aqua) }
}

extension NSMenu {
    /// Opened over the canvas, a menu would otherwise take on the canvas's appearance.
    @MainActor func inAppAppearance() -> NSMenu {
        appearance = NSApp.effectiveAppearance
        return self
    }
}
