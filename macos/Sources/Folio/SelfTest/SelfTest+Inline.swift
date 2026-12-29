import AppKit
import FolioKit

/// The cards in the text under their rows (View ▸ Comments Inline), in the preview and the source.
extension SelfTest {
    /// The preview is showing with the comments pane open; left that way, with the file as it was.
    func inlineChecks() async {
        let original = disk()
        let wasInline = AppConfig.commentsInline
        AppConfig.commentsInline = false
        // Filler after it, so the window can scroll the lines with cards to its top.
        let filler = (1...30).map { "Filler paragraph \($0)." }.joined(separator: "\n\n")
        replaceFile(
            "# Inline\n\nFirst paragraph with two notes in it.\n\nSecond paragraph stays plain.\n\nLast line here.\n\n\(filler)\n"
        )
        _ = await until(seconds: 8) { self.previewText.contains("Last line here.") }
        // A thread a collapsed card has something to cut short in: a long comment and a reply.
        var longThread = commentJSON("in3", before: "Last ", target: "line here")
        longThread["comment"] =
            "A longer comment, so the collapsed card has more to cut off: it runs past the width of the column, on to a second line."
        longThread["replies"] = [
            [
                "id": "in3-r1", "author": "me", "source": "local",
                "body": "And a reply, which the collapsed card counts.",
                "created": "2026-01-01T00:01:00Z",
            ]
        ]
        // A suggestion in a row with cards: what it would put in is drawn on its line, above the cards.
        var suggestion = commentJSON("in2", before: "First paragraph with two ", target: "notes")
        suggestion["kind"] = "replace"
        suggestion["replacement"] = "remarks"
        replaceSidecar([
            commentJSON("in1", before: "First paragraph ", target: "with two"),
            suggestion,
            longThread,
            commentJSON("in4", before: "no such text anywhere ", target: "nowhere"),
        ])
        _ = await until(seconds: 8) {
            self.pane.anchorsKnown && self.pane.anchors.count == 3 && self.pane.cards.count == 4
        }

        let toggle = NSMenuItem(
            title: "",
            action: #selector(EditorWindowController.toggleCommentsInline(_:)),
            keyEquivalent: ""
        )
        await check("Comments Inline is dimmed while the comments pane is open") {
            !self.controller.validateMenuItem(toggle)
        }
        send("toggleComments:")
        _ = await until { !self.controller.commentsOn && self.controller.scrollHost.paneWidth == 0 }

        // The top of the line where `words` start, in the text that is showing.
        func top(of words: String) -> CGFloat? {
            let textView: NSTextView = controller.sourceOn ? sourceView.textView : previewView.textView
            let at = (textView.string as NSString).range(of: words).location
            guard at != NSNotFound, let spot = TextSurface.position(of: at, in: textView) else { return nil }
            return CGFloat(spot.top)
        }
        let canvas = controller.scrollHost.floatingHost
        func card(_ id: String) -> AnnotationCardView? { pane.cards[id] }
        // Each card in the text under its row, the two of the first row in document order, and the text
        // after a row below its cards.
        func underRows(next: String) -> Bool {
            guard let in1 = card("in1"), let in2 = card("in2"), let in3 = card("in3"),
                let row1 = pane.anchors["in1"]?.row, let row3 = pane.anchors["in3"]?.row,
                let after = top(of: next)
            else { return false }
            let inText = [in1, in2, in3].allSatisfy {
                $0.superview === canvas && $0.isInline && abs($0.frame.minX - pane.surface.inlineColumn.left) < 1
            }
            return inText && in1.frame.minY >= row1.bottom && in1.frame.maxY <= in2.frame.minY && in2.frame.maxY < after
                && in3.frame.minY >= row3.bottom
        }

        let plainTop = top(of: "Second paragraph")
        send("toggleCommentsInline:")
        await check("Comments Inline is ticked and can be turned off again while the pane is closed") {
            AppConfig.commentsInline && self.controller.validateMenuItem(toggle) && toggle.state == .on
        }
        await check("in the preview, every card sits under its paragraph, in document order") {
            await self.until(seconds: 8) { underRows(next: "Second paragraph") }
        }
        await check("Collapse All Comments folds every inline card and Expand All Comments opens them again") {
            let fold = NSMenuItem(
                title: "",
                action: #selector(EditorWindowController.collapseAllComments(_:)),
                keyEquivalent: ""
            )
            guard self.controller.validateMenuItem(fold) else { return false }
            send("collapseAllComments:")
            guard await self.until(seconds: 4, { self.pane.cards.values.allSatisfy(\.isCollapsed) }) else {
                return false
            }
            send("expandAllComments:")
            return await self.until(seconds: 4) { self.pane.cards.values.allSatisfy { !$0.isCollapsed } }
        }
        await check("the text after a paragraph with cards moves down to make room for them") {
            guard let plainTop, let moved = top(of: "Second paragraph"), let in1 = card("in1"), let in2 = card("in2")
            else { return false }
            return moved >= plainTop + in1.frame.height + in2.frame.height
        }
        await check("a card not found in the document is parked after the text, dimmed") {
            guard let lost = card("in4"), let in3 = card("in3") else { return false }
            return lost.superview === canvas && lost.isUnanchored && lost.frame.minY > in3.frame.maxY
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-inline-preview.png")
        }

        // Collapsing folds a card to one line; focusing it opens it again.
        press("collapse", inCardOf: "in1")
        await check("Collapse folds an inline card to its header and one line, the card under it right below") {
            await self.until {
                guard let in1 = card("in1"), let in2 = card("in2") else { return false }
                return in1.isCollapsed && in1.frame.height == AnnotationCardView.collapsedHeight
                    && abs(in2.frame.minY - (in1.frame.maxY + 6)) < 1
            }
        }
        await check("focusing a collapsed card opens it") {
            self.pane.reveal(annotation: "in1")
            return await self.until { card("in1")?.isCollapsed == false && card("in1")?.isFocused == true }
        }
        previewView.textView.onPointer?()
        previewView.textView.onClick?(nil)
        await check("a click on plain text drops the focus and leaves the cards in the text") {
            await self.until { self.pane.focusedID == nil && underRows(next: "Second paragraph") }
        }

        // A collapsed card in focus is a peek: it folds again when the focus moves on, unless the reader
        // did something with it or expanded it for good.
        let j = keyEvent("j", .control, code: 38)
        let k = keyEvent("k", .control, code: 40)
        await check("the focus moving on folds a collapsed card it opened again") {
            guard await self.until({ card("in1")?.isCollapsed == true }) else { return false }
            self.send("collapseAllComments:")
            _ = await self.until { self.pane.cards.values.allSatisfy(\.isCollapsed) }
            self.pane.reveal(annotation: "in1")
            let peek = await self.until { card("in1")?.isCollapsed == false }
            _ = self.pane.handleKey(j)
            let folded = await self.until {
                self.pane.focusedID == "in2" && card("in1")?.isCollapsed == true && card("in2")?.isCollapsed == false
            }
            return peek && folded
        }
        await check("typing a reply in a card opened by the focus keeps it open when the focus moves on") {
            guard let in2 = card("in2") else { return false }
            in2.replyBox.textView.string = "A draft"
            in2.replyBox.textView.didChangeText()
            _ = self.pane.handleKey(j)
            let kept = await self.until {
                self.pane.focusedID == "in3" && card("in2")?.isCollapsed == false && card("in3")?.isCollapsed == false
            }
            in2.replyBox.clear()
            return kept
        }
        await check("⌥⌘← folds the card in focus, ⌃J carries on after it, and ⌥⌘→ keeps a card open") {
            let view = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" }
            let foldItem = view?.items.first { $0.action == #selector(EditorWindowController.collapseComment(_:)) }
            let allItem = view?.items.first { $0.action == #selector(EditorWindowController.collapseAllComments(_:)) }
            guard foldItem?.keyEquivalentModifierMask == [.command, .option],
                allItem?.keyEquivalentModifierMask == [.command, .option, .shift],
                let foldItem, self.controller.validateMenuItem(foldItem)
            else { return false }
            self.send("collapseComment:")
            let folded = await self.until { self.pane.focusedID == nil && card("in3")?.isCollapsed == true }
            _ = self.pane.handleKey(j)
            let carried = await self.until { self.pane.focusedID == "in1" }
            self.send("expandComment:")
            _ = self.pane.handleKey(k)
            let kept = await self.until { self.pane.focusedID == "in3" && card("in1")?.isCollapsed == false }
            return folded && carried && kept
        }
        send("expandAllComments:")
        _ = pane.handleKey(keyEvent("\u{1b}", [], code: 53))
        _ = await until { self.pane.focusedID == nil && self.pane.cards.values.allSatisfy { !$0.isCollapsed } }
        press("collapse", inCardOf: "in3")
        _ = await until { card("in3")?.isCollapsed == true }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            try? await Task.sleep(nanoseconds: 400_000_000)
            await snapshot("\(base)-inline-collapsed.png")
        }

        // The source: the cards under the lines, and they follow the text as it is typed.
        send("toggleSource:")
        _ = await until { self.controller.sourceOn && !self.sourceView.isHidden }
        await check("in the source, every card sits under its line") {
            await self.until(seconds: 8) { underRows(next: "Second paragraph") }
        }
        await check("a card collapsed in the preview is still collapsed in the source") {
            card("in3")?.isCollapsed == true
        }
        let textView = sourceView.textView
        let before = card("in1")?.frame.minY ?? 0
        controller.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("A line typed above.\n\n", replacementRange: NSRange(location: 0, length: 0))
        await check("typing above a line moves its cards down with it") {
            await self.until { (card("in1")?.frame.minY ?? 0) > before + 10 && underRows(next: "Second paragraph") }
        }
        // After the annotated words, so both annotations are still found when the preview anchors them again.
        let notes = (textView.string as NSString).range(of: "notes in it")
        textView.insertText(" really", replacementRange: NSRange(location: notes.location + 5, length: 0))
        await check("typing in the annotated line keeps its cards under it") {
            await self.until { underRows(next: "Second paragraph") }
        }
        await check("in the source, a suggestion's text is drawn on its line, not in the room under it for the cards") {
            await self.until {
                guard let suggestion = textView.suggestions.first, let box = textView.box(for: suggestion),
                    let row = self.pane.anchors["in2"]?.row, let in1 = card("in1")
                else { return false }
                let bottom = textView.frame.minY + box.maxY
                return bottom <= row.bottom + 0.5 && bottom < in1.frame.minY
            }
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-inline-source.png")
        }
        _ = await until(seconds: 5) { !self.sourceView.hasUnsavedEdits }
        send("toggleSource:")
        _ = await until { !self.controller.sourceOn }

        // Opening the pane takes the cards out of the text.
        send("toggleComments:")
        await check("opening the pane moves the cards into it and gives the text its room back") {
            await self.until {
                guard let in1 = card("in1"), let next = top(of: "Second paragraph"),
                    let row = self.pane.anchors["in1"]?.row
                else {
                    return false
                }
                return self.controller.scrollHost.paneWidth > 300 && in1.superview === self.controller.scrollHost.gutter
                    && !in1.isInline
                    && abs(next - row.next) < 1
            }
        }

        // Room coming and going above the line at the top of the window does not move that line.
        let host = controller.scrollHost
        if let second = top(of: "Second paragraph") {
            host.contentView.scroll(to: NSPoint(x: 0, y: second + 5 - host.contentInsets.top))
            host.reflectScrolledClipView(host.contentView)
        }
        func onScreen() -> CGFloat { (top(of: "Second paragraph") ?? 0) - host.visibleDocumentRect.minY }
        let shownAt = onScreen()
        let scrolledTo = host.visibleDocumentRect.minY
        send("toggleComments:")
        await check("closing the pane puts the cards in the text without moving the line at the top of the window") {
            let kept = await self.until {
                !self.controller.commentsOn && host.paneWidth == 0 && card("in1")?.superview === canvas
                    && abs(onScreen() - shownAt) < 2
            }
            if !kept {
                print(
                    "    the line was \(shownAt) from the top, now \(onScreen()); the window was at \(scrolledTo), now \(host.visibleDocumentRect.minY);"
                        + " the document is \(host.documentView?.frame.height ?? 0) tall, in1 is in the text: \(card("in1")?.superview === canvas)"
                )
            }
            return kept
        }

        // The card of an accepted suggestion shows its check and closes up where it was, not after the text.
        func acceptedStays(_ id: String) -> Bool {
            guard let going = card(id), going.superview != nil else { return false }
            let was = going.frame.minY
            press("accept", inCardOf: id)
            let stayed = going.superview != nil && going.acceptance != nil && abs(going.frame.minY - was) < 30
            if !stayed { print("    the card was at \(was), now at \(going.frame.minY)") }
            return stayed
        }
        await check("the card of an accepted suggestion goes from under its row") { acceptedStays("in2") }
        send("toggleComments:")
        _ = await until { self.controller.commentsOn && host.paneWidth > 300 }
        var another = commentJSON("in5", before: "Second paragraph stays ", target: "plain")
        another["kind"] = "replace"
        another["replacement"] = "as it is"
        replaceSidecar([another])
        // The cards before it go first, and it glides up as they do: accepted once they are gone and it is still.
        // Still is not enough: an accepted card holds its place for a while before it closes up.
        var last: CGFloat?
        _ = await until(seconds: 8, every: 0.1) {
            guard self.pane.anchors["in5"] != nil, let new = card("in5"), new.superview === host.gutter,
                self.pane.cards.count == 1,
                host.gutter.subviews.allSatisfy({ $0 === new || !($0 is AnnotationCardView) })
            else { return false }
            defer { last = new.frame.minY }
            return new.frame.minY == last
        }
        await check("the card of an accepted suggestion goes from its place in the pane") { acceptedStays("in5") }

        AppConfig.commentsInline = wasInline
        replaceSidecar([])
        replaceFile(original)
        _ = await until(seconds: 8) { !self.previewText.contains("Last line here.") }
    }
}
