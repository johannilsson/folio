import Foundation

/// What the View menu's items read, by the state of the window in front.
public enum MenuTitles {
    /// A pane's item says what choosing it does: Show while the pane is hidden, Hide while it is shown.
    public static func pane(_ name: String, shown: Bool) -> String {
        (shown ? "Hide " : "Show ") + name
    }

    /// The mode item names the mode it switches to.
    public static func mode(sourceOn: Bool) -> String {
        sourceOn ? "Show Preview" : "Show Markdown Source"
    }
}
