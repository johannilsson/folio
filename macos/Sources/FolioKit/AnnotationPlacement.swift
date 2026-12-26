/// Whether a pending annotation has its place in the text, and what follows from it for its card.
public enum AnnotationPlacement: Equatable {
    /// In the text, or not looked for yet.
    case placed
    /// Its words are in the text more than once: it is shown at the first place, which may not be the one meant.
    case ambiguous
    /// Its words are not in the text.
    case missing

    /// What the card says about it, nil when there is nothing to say.
    public var note: String? {
        switch self {
        case .placed: return nil
        case .ambiguous: return "Fits several places"
        case .missing: return "Not found in document"
        }
    }

    /// Whether the card's check can be pressed. A comment can always be resolved; accepting a suggestion edits the
    /// text, which needs the one place it is meant for, and accepting a highlight edits nothing.
    public func canAccept(_ kind: AnnotationKind) -> Bool {
        switch self {
        case .placed: return true
        case .ambiguous: return kind == .comment || kind == .highlight
        case .missing: return kind == .comment
        }
    }
}
