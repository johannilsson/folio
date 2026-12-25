import Foundation

/// One edit of a sidecar, as libfolio applies it (`edit::Edit` in src/edit.rs). New annotations and replies are
/// the reader's own, written here.
public enum SidecarEdit {
    /// Rejects a suggestion or dismisses a comment: the annotation stays in the file, resolved.
    case resolve(id: String)
    /// Puts an annotation back exactly as given, as the sidecar's JSON has it: this app's model may not know all of it.
    case restore(annotation: [String: Any])
    /// Adds a comment on `target`, which stands after `contextBefore` in the rendered text.
    case addComment(contextBefore: String, target: String, comment: String)
    /// Marks a change in the file as kept by the reader. `target` is nil for text that was taken out.
    case markReviewed(contextBefore: String, target: String?)
    /// Takes an annotation out: the undo of `addComment` and `markReviewed`.
    case remove(id: String)
    /// Adds a reply to an annotation's thread.
    case reply(id: String, body: String)
    /// Changes what a comment, or the note of a suggestion, says.
    case editComment(id: String, comment: String)

    /// The edit as the JSON object libfolio reads.
    var object: [String: Any] {
        switch self {
        case .resolve(let id):
            return ["op": "resolve", "id": id]
        case .restore(let annotation):
            return ["op": "restore", "annotation": annotation]
        case .addComment(let contextBefore, let target, let comment):
            return [
                "op": "add_comment", "context_before": contextBefore, "target": target, "comment": comment,
                "author": "me", "source": "local",
            ]
        case .markReviewed(let contextBefore, let target):
            var object = ["op": "mark_reviewed", "context_before": contextBefore, "author": "me"]
            object["target"] = target
            return object
        case .remove(let id):
            return ["op": "remove", "id": id]
        case .reply(let id, let body):
            return ["op": "reply", "id": id, "body": body, "author": "me", "source": "local"]
        case .editComment(let id, let comment):
            return ["op": "edit_comment", "id": id, "comment": comment]
        }
    }
}
