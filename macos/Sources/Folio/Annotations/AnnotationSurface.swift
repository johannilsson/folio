import AppKit
import FolioKit

/// Where a surface drew an annotation: its top-left and line height, in the scrolling canvas's
/// coordinates, and its place in the document, which orders the cards.
struct AnchorRect: Equatable {
    var id: String
    var from: Int
    var top: Double
    var bottom: Double
    var left: Double
    /// The row its text ends in, which its card goes under when the cards are inline.
    var row: CardLayout.Row?
    /// Its words are in the text more than once, and this is the first place.
    var isAmbiguous: Bool
}

/// The text the reader has selected, and the words an annotation on it is anchored by.
struct SelectionInfo: Equatable {
    var from: Int
    var to: Int
    /// The first line of the selection.
    var top: Double
    var bottom: Double
    /// The bottom of its last line.
    var endBottom: Double
    var left: Double
    var right: Double
    var target: String
    var contextBefore: String
}

/// What the annotation UI needs from whatever shows the text: the rendered preview or
/// the markdown source (both native text views). The cards, pane, open card, Comment button, form
/// and toast are the same for both (`AnnotationController`); a surface draws the highlights and
/// reports where annotations are, what is selected and what was clicked.
@MainActor
protocol AnnotationSurface: AnyObject {
    /// Where each pending annotation starts, once the surface has anchored them, and whenever it changes.
    var onAnchors: (([AnchorRect]) -> Void)? { get set }
    /// The selected text, or nil when nothing is selected.
    var onSelection: ((SelectionInfo?) -> Void)? { get set }
    /// The annotation clicked in the text, or nil for a click on plain text.
    var onFocus: ((String?) -> Void)? { get set }
    /// The annotation under the mouse in the text, or nil.
    var onHover: ((String?) -> Void)? { get set }
    /// The mouse was pressed somewhere in the text, before the surface acted on it.
    var onPointer: (() -> Void)? { get set }

    /// The annotations drawn stronger: the one in focus and the one under the mouse.
    var emphasized: Set<String> { get set }

    /// The annotation under the mouse right now. The text can move under a still mouse (scrolling),
    /// which sends no event.
    func annotationUnderMouse() -> String?

    /// Whether the keyboard is in the text, so the Comment button over a selection is wanted.
    var hasKeyboardFocus: Bool { get }
    /// Gives the keyboard back to the text.
    func focusText()
    /// Turns the selection into a caret after it, as after commenting on it: the Comment button goes.
    func collapseSelection()

    /// The window's clock, which the marks move on (a new one painting in, emphasis coming and going).
    var motionClock: FrameClock? { get set }
    /// Annotations are about to come (`arriving`) or go (`leaving`, rejected or dismissed, so their words stay):
    /// their marks paint in or fade out. Called before `annotationsChanged`, while the leaving ones are still placed.
    func animateMarks(arriving: Set<String>, leaving: Set<String>)
    /// The pending annotations changed. The preview reads the sidecar itself; the source anchors them here.
    func annotationsChanged(_ pending: [Annotation])
    /// Keeps the text being commented on highlighted while the form is open.
    func setPending(_ range: (from: Int, to: Int)?)
    /// Puts the caret at the start of an annotation.
    func select(annotation id: String)
    /// Selects a passage of the text (a `folio://passage` link) and says where it is, or nil when the
    /// text no longer has it.
    func select(passage text: String, before: String) -> (top: Double, bottom: Double)?
    /// Saves pending edits, so accepting patches the text as it is on screen. Returns whether they are saved:
    /// when not, the reader has been told or asked, and the file must be left as it is.
    func flush() -> Bool
    /// The text changes only once the reloaded document arrives; flash it then. nil when there is nothing to flash.
    func flashAfterReload(_ text: String?)

    // The changes since the last commit. `AnnotationController` keeps the committed text and which runs are open; a
    // surface is given them, finds the runs in its text and draws them there.

    /// The file as last committed, which the text is compared with; nil outside git or before it is read.
    var committedText: String? { get set }
    /// What the sidecar says about the changes: the suggestions accepted in this file, whose text explains the runs it
    /// is all of, and the marks the reader made on changes (Keep).
    var explanations: (accepted: [Annotation], reviewed: [Annotation]) { get set }
    /// The runs (`PreviewChanges.Run.id`) to show opened in place.
    var openChanges: Set<Int> { get set }
    /// The runs of changes, placed in the text on screen. They have the same ids in both surfaces.
    var runs: PreviewChanges { get }
    /// Which of a run's places the caret is compared with.
    var changePlace: KeyPath<PreviewChanges.Run, NSRange> { get }
    /// The markdown the runs are of: the file, or in the source the text with what is typed.
    var markdown: String { get }
    /// Where the caret is in the text on screen.
    var caret: Int { get }
    /// Where the open runs are: each gets a card.
    var onChanges: (([ChangeAnchor]) -> Void)? { get set }
    /// A change's bar was tapped: the id of its run.
    var onToggleChange: ((Int) -> Void)? { get set }
    /// Puts the caret at the start of the run and says where that is, or nil when it is not there.
    func select(change id: Int) -> (top: Double, bottom: Double)?
    /// Selects the words of the run, for a comment on them. Returns whether it has any.
    func selectWords(ofChange id: Int) -> Bool
    /// Puts the lines of the run back as committed. Returns whether it did.
    func revertChange(_ id: Int) -> Bool

    // Inline cards (View ▸ Comments Inline), which sit in the text under the row their text ends in.

    /// The row holding the file's character at `index`: a block of the preview, a line of the source.
    func row(at index: Int) -> CardLayout.Row?
    /// The row that ends where `row` did (its `end`, a character on screen), as the text is laid out now.
    func row(again row: CardLayout.Row) -> CardLayout.Row?
    /// The row of what an accepted suggestion left in the file.
    func row(of place: CardMotion.AcceptedPlace) -> CardLayout.Row?
    /// Leaves room after rows (by `CardLayout.Row.end`) for the cards under them; empty for none.
    /// The text moves, and the surface reports where the annotations are now. Returns whether the room changed.
    @discardableResult
    func setInlineRoom(_ room: [Int: CGFloat]) -> Bool
    /// The character on the line at `y` (canvas coordinates), and the top of that line: what to keep in place.
    func lineMark(at y: CGFloat) -> (index: Int, top: CGFloat)?
    /// The top of the line the character at `index` is on, in the canvas's coordinates.
    func lineTop(of index: Int) -> CGFloat?
    /// Where inline cards go across: the left of the text column and its width, in the canvas's coordinates.
    var inlineColumn: (left: CGFloat, width: CGFloat) { get }
}
