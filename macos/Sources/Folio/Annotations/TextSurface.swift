import AppKit
import FolioKit

/// What the two text surfaces, the markdown source and the preview, do the same way on their
/// `NSTextView`: anchor annotations in the markdown, draw them as marks, say where a character is, build
/// the selection the annotation UI needs, find and flash. What differs (how the text is edited, how a
/// position in the text is a position in the file) stays in the surfaces.
@MainActor
enum TextSurface {
    /// The text column. A window wider than it leaves the rest at the sides, which only the preview's tables and
    /// pictures use.
    static let column: CGFloat = 760

    /// Where each annotation is in the markdown `text`, as UTF-16 ranges, found with the same matcher the CLI uses.
    static func anchor(_ pending: [Annotation], in text: String) -> [String: NSRange] {
        guard !pending.isEmpty else { return [:] }
        let anchors = pending.map { Rust.Anchor(id: $0.id, contextBefore: $0.contextBefore, target: $0.target) }
        return (try? Rust.anchor(anchors, in: text)) ?? [:]
    }

    /// Where a passage is in the markdown `text`, found the way an annotation's target is: `before` is the
    /// rendered words just ahead of it, for a passage that appears more than once.
    static func anchorPassage(text target: String, before: String, in text: String) -> NSRange? {
        let passage = Rust.Anchor(id: "passage", contextBefore: before, target: target)
        return (try? Rust.anchor([passage], in: text))?[passage.id]
    }

    /// Draws each annotation over its text without touching the text: temporary attributes. `ranges` are
    /// where the annotations are in the text on screen, `pendingRange` the text being commented on, `ghosts`
    /// backgrounds drawn over all that (each with its alpha), as they are.
    /// Returns where suggestions would insert text (zero-width annotations), which the source marks.
    /// `emphasis` is how strongly each annotation in focus or under the mouse stands out, 0 to 1 (absent: 0);
    /// `strength` scales how strongly one is drawn (absent: 1): a new one glows, one that went fades.
    /// `painter` has what was drawn last in this text view. With `changedOnly` (a frame of the marks' motion)
    /// only the characters whose marks changed are drawn again, if the text is still the one drawn on;
    /// otherwise every mark is cleared and drawn again.
    @discardableResult
    static func applyMarks(
        in textView: NSTextView,
        painter: MarkPainter,
        changedOnly: Bool = false,
        pending: [Annotation],
        ranges: [String: NSRange],
        pendingRange: NSRange?,
        emphasis: [String: CGFloat] = [:],
        strength: [String: CGFloat] = [:],
        ghosts: [(range: NSRange, alpha: CGFloat)] = []
    ) -> [Int] {
        guard let layoutManager = textView.layoutManager else { return [] }
        let text = textView.string as NSString
        let whole = text.fullRange
        var runs: [MarkRuns.Run<MarkLook>] = []
        // A mark is drawn line by line and never over a line break: the background of a break runs to
        // the edge of the line, outside the text column.
        func mark(_ look: MarkLook, _ range: NSRange) {
            let range = NSIntersectionRange(range, whole)
            var start = range.location
            for index in range.location...max(range.location, range.upperBound) {
                let atBreak =
                    index < range.upperBound
                    && "\n\r\u{2028}\u{2029}".contains(Character(UnicodeScalar(text.character(at: index)) ?? " "))
                guard atBreak || index == range.upperBound else { continue }
                if index > start {
                    runs.append(MarkRuns.Run(range: NSRange(location: start, length: index - start), look: look))
                }
                start = index + 1
            }
        }
        var inserts: [Int] = []
        for annotation in pending {
            guard let range = ranges[annotation.id] else { continue }
            // The annotation in focus or under the mouse (its card or its text) is drawn stronger.
            let strong = emphasis[annotation.id] ?? 0
            let scale = strength[annotation.id] ?? 1
            func alpha(_ value: CGFloat) -> CGFloat { min(1, max(0, value * scale)) }
            func between(_ plain: CGFloat, _ stronger: CGFloat) -> CGFloat { plain + (stronger - plain) * strong }
            switch annotation.kind {
            case .comment, .highlight:
                // Comments and highlights keep a tint, in the theme's comment colour.
                var look = MarkLook(background: MarkLook.Paint(.comment, alpha(between(0.22, 0.42))))
                if strong > 0.01 {
                    look.underline = MarkLook.Line(
                        style: NSUnderlineStyle.thick.rawValue,
                        paint: MarkLook.Paint(.comment, alpha(strong))
                    )
                }
                mark(look, range)
            case .replace, .delete:
                // A suggestion is lines, not a block: the words it would take out are struck with a 2 px line in the
                // red of a removal (a delete is underlined as well). Only the one in focus gets a tint.
                var look = MarkLook(
                    strikethrough: MarkLook.Line(
                        style: NSUnderlineStyle.thick.rawValue,
                        paint: MarkLook.Paint(.removed, alpha(between(0.75, 1)))
                    )
                )
                if strong > 0.01 {
                    look.background = MarkLook.Paint(.removed, alpha(strong * AnnotationStyle.suggestionTint))
                }
                if annotation.kind == .delete {
                    look.underline = MarkLook.Line(
                        style: NSUnderlineStyle.single.rawValue,
                        paint: MarkLook.Paint(.removed, alpha(between(0.75, 1)))
                    )
                }
                mark(look, range)
            case .insert:
                inserts.append(range.location)
            default: break
            }
        }
        if let pendingRange {
            // The text being commented on keeps a soft band in the theme's accent while the form has focus.
            mark(MarkLook(background: MarkLook.Paint(.accent, 0.18)), pendingRange)
        }
        for ghost in ghosts {
            // The words a suggestion would put in, when it is in focus or under the mouse: underlined and tinted green.
            let focus = min(1, ghost.alpha / 0.3)
            runs.append(
                MarkRuns.Run(
                    range: ghost.range,
                    look: MarkLook(
                        background: MarkLook.Paint(.added, focus * AnnotationStyle.suggestionTint),
                        underline: MarkLook.Line(
                            style: NSUnderlineStyle.single.rawValue,
                            paint: MarkLook.Paint(.added, focus)
                        )
                    )
                )
            )
        }
        // Removing the marks over the whole text has the whole text drawn again: a frame draws again only
        // where they changed.
        var redraw = [whole]
        if changedOnly, let drawn = painter.text, drawn.isEqual(to: text as String) {
            redraw = MarkRuns.changed(from: painter.runs, to: runs)
        }
        for range in redraw {
            for key in [
                NSAttributedString.Key.backgroundColor, .strikethroughStyle, .strikethroughColor, .underlineStyle,
                .underlineColor,
            ] {
                layoutManager.removeTemporaryAttribute(key, forCharacterRange: range)
            }
        }
        for run in runs {
            for range in redraw {
                let part = NSIntersectionRange(run.range, range)
                if part.length > 0 {
                    layoutManager.addTemporaryAttributes(run.look.attributes, forCharacterRange: part)
                }
            }
        }
        painter.runs = runs
        painter.text = text
        return inserts
    }

    /// Where a character is, in the coordinates of the view the text view is in: the top and bottom of its
    /// line, and how far along that line it is.
    struct Position {
        let top: Double
        let bottom: Double
        let left: Double
    }

    static func position(of index: Int, in textView: NSTextView) -> Position? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
            let length = textView.textStorage?.length, length > 0
        else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(index, length - 1))
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = textView.textContainerOrigin
        var x = layoutManager.location(forGlyphAt: glyph).x + line.minX + origin.x
        if index >= length {
            x =
                layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
                + origin.x
        }
        return Position(
            top: Double(textView.frame.minY + line.minY + origin.y),
            bottom: Double(textView.frame.minY + line.maxY + origin.y),
            left: Double(textView.frame.minX + x)
        )
    }

    /// Puts the caret at the start of the run `id` of `runs` and says where that is, or nil when it is not there.
    /// Measured after the caret is there: in the source, moving it folds and unfolds pictures, which moves the text.
    static func select(change id: Int, of runs: PreviewChanges, in textView: NSTextView)
        -> (top: Double, bottom: Double)?
    {
        guard let run = runs.run(id: id) else { return nil }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: run.range.location, length: 0))
        guard let spot = position(of: run.range.location, in: textView) else { return nil }
        return (spot.top, spot.bottom)
    }

    /// Selects the words of the run `id` of `runs`, for a comment on them. Returns whether it has any.
    static func selectWords(ofChange id: Int, of runs: PreviewChanges, in textView: NSTextView) -> Bool {
        guard let run = runs.run(id: id), run.kind != .deleted, run.range.length > 0 else { return false }
        textView.setSelectedRange(run.range)
        return true
    }

    /// Where the open runs of `surface` are in its `textView`, for their cards; `found` is what explains them. A run
    /// is placed by its `range`, which in the source is its lines in the file without the last line break.
    static func changeAnchors(of surface: AnnotationSurface, found: ChangeExplanations, in textView: NSTextView)
        -> [ChangeAnchor]
    {
        let runs = surface.runs.runs
        let open = surface.openChanges
        let markdown = surface.markdown
        return runs.enumerated().compactMap { index, run in
            guard open.contains(run.id), let first = position(of: run.range.location, in: textView),
                let last = position(of: max(run.range.location, run.range.upperBound - 1), in: textView)
            else { return nil }
            return ChangeAnchor(
                id: run.id,
                kind: run.kind,
                top: first.top,
                bottom: last.bottom,
                left: first.left,
                from: run.source.location,
                line: run.line,
                number: index + 1,
                total: runs.count,
                summary: run.summary,
                state: found.state(of: run, in: markdown)
            )
        }
    }

    /// The row that ends with the character at `end`, which inline cards go under: where its text ends
    /// (`below` further down, for what is painted round it) and where the text after it starts without
    /// the room `room` leaves after it.
    static func row(ending end: Int, in textView: NSTextView, room: InlineRoom, below: CGFloat = 0) -> CardLayout.Row? {
        guard let layoutManager = textView.layoutManager, let length = textView.textStorage?.length, length > 0 else {
            return nil
        }
        let end = min(max(0, end), length - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: end)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = textView.frame.minY + textView.textContainerOrigin.y
        // What is drawn past the row's text (a suggestion that wraps) counts as the row's: the cards go under it.
        return CardLayout.Row(
            end: end,
            bottom: y + used.maxY + (room.drawn[end] ?? 0) + below,
            next: y + line.maxY - (room.room[end] ?? 0)
        )
    }

    /// The character on the line at `y` (in the coordinates of the view the text view is in), and the
    /// top of that line.
    static func mark(at y: CGFloat, in textView: NSTextView) -> (index: Int, top: CGFloat)? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
            let length = textView.textStorage?.length, length > 0
        else { return nil }
        let local = NSPoint(x: 0, y: y - textView.frame.minY - textView.textContainerOrigin.y)
        let index = layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: local, in: container))
        guard let spot = position(of: index, in: textView) else { return nil }
        return (index, CGFloat(spot.top))
    }

    /// The selection of `displayRange` (what is selected in the text view) as the annotation UI needs it.
    /// `fileRange` is the same text in the markdown `document`, whose rendered words anchor a comment
    /// (what agents and the preview anchor by, without markdown syntax); only a selection of markup or
    /// code has none, and then the raw text is used.
    static func selection(in textView: NSTextView, displayRange range: NSRange, fileRange: NSRange, document: String)
        -> SelectionInfo?
    {
        guard range.length > 0, let layoutManager = textView.layoutManager, let container = textView.textContainer,
            let first = position(of: range.location, in: textView)
        else { return nil }
        let text = document as NSString
        let last = position(of: max(range.location, range.upperBound - 1), in: textView) ?? first
        let box = layoutManager.boundingRect(
            forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
            in: container
        )
        let origin = textView.textContainerOrigin
        let target: String
        let contextBefore: String
        if let rendered = try? Rust.renderedSelection(doc: document, range: fileRange) {
            target = rendered.target
            contextBefore = rendered.contextBefore
        } else {
            target = text.substring(with: fileRange)
            // 30 UTF-16 units back, moved on to the start of a character so a pair is not cut in half.
            let start = text.rangeOfComposedCharacterSequence(at: max(0, fileRange.location - 30)).location
            let from =
                start < fileRange.location - 30 ? text.rangeOfComposedCharacterSequence(at: start).upperBound : start
            contextBefore = text.substring(
                with: NSRange(
                    location: min(from, fileRange.location),
                    length: fileRange.location - min(from, fileRange.location)
                )
            )
        }
        return SelectionInfo(
            from: fileRange.location,
            to: fileRange.upperBound,
            top: first.top,
            bottom: first.bottom,
            endBottom: last.bottom,
            left: Double(textView.frame.minX + box.minX + origin.x),
            right: Double(textView.frame.minX + box.maxX + origin.x),
            target: target,
            contextBefore: contextBefore
        )
    }

    /// The annotation whose text the character at `index` is in (or just after, unless `strict`), if any.
    static func annotation(at index: Int, in pending: [Annotation], ranges: [String: NSRange], strict: Bool = false)
        -> String?
    {
        pending.first { annotation in
            guard let range = ranges[annotation.id] else { return false }
            return index >= range.location && (strict ? index < range.upperBound : index <= range.upperBound)
        }?.id
    }

    /// The character under `point` (in the text view's coordinates), or nil when the point is not on
    /// the text: past the end of a line, or between lines.
    static func character(at point: NSPoint, in textView: NSTextView) -> Int? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
            let length = textView.textStorage?.length, length > 0
        else { return nil }
        let origin = textView.textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: local, in: container, fractionOfDistanceThroughGlyph: nil)
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.contains(local) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    /// Selects the next (or previous) match of `text`, wrapping round, and shows it. A match for which
    /// `skip` is true (text that is on screen but not in the file) is passed over. Returns whether there is one.
    @discardableResult
    static func find(_ text: String, backwards: Bool, in textView: NSTextView, skip: (NSRange) -> Bool = { _ in false })
        -> Bool
    {
        guard !text.isEmpty else { return false }
        let all = textView.string as NSString
        let selection = textView.selectedRange()
        var options: NSString.CompareOptions = [.caseInsensitive]
        if backwards { options.insert(.backwards) }
        func match(in range: NSRange) -> NSRange {
            var rest = range
            while rest.length > 0 {
                let found = all.range(of: text, options: options, range: rest)
                guard found.location != NSNotFound else { break }
                if !skip(found) { return found }
                rest =
                    backwards
                    ? NSRange(location: range.location, length: found.location - range.location)
                    : NSRange(location: found.upperBound, length: range.upperBound - found.upperBound)
            }
            return NSRange(location: NSNotFound, length: 0)
        }
        let ahead =
            backwards
            ? NSRange(location: 0, length: selection.location)
            : NSRange(location: selection.upperBound, length: all.length - selection.upperBound)
        var found = match(in: ahead)
        if found.location == NSNotFound { found = match(in: all.fullRange) }
        guard found.location != NSNotFound else { return false }
        textView.setSelectedRange(found)
        textView.scrollRangeToVisible(found)
        textView.showFindIndicator(for: found)
        return true
    }

    /// Briefly highlights `text`, the first time it is in the text view, then calls `restore` to draw the marks
    /// again (with `painter`, which draws them all again).
    static func flash(_ text: String, in textView: NSTextView, painter: MarkPainter, then restore: @escaping () -> Void)
    {
        guard let layoutManager = textView.layoutManager else { return }
        let found = (textView.string as NSString).range(of: text)
        guard found.location != NSNotFound else { return }
        layoutManager.addTemporaryAttribute(
            .backgroundColor,
            value: NSColor.systemYellow.withAlphaComponent(0.5),
            forCharacterRange: found
        )
        // The next marks drawn, whenever, clear the highlight with everything else.
        painter.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { restore() }
    }
}

/// What `TextSurface.applyMarks` last drew in one text view, so that a frame of the marks' motion draws again
/// only the characters whose marks changed. Each surface has one.
@MainActor
final class MarkPainter {
    fileprivate var runs: [MarkRuns.Run<MarkLook>] = []
    /// The text the runs were drawn on; nil when the next marks are drawn all again.
    fileprivate var text: NSString?

    /// Something else was drawn in the text: the next marks are cleared and drawn all again.
    func invalidate() {
        text = nil
    }
}

/// How a run of a mark looks: its background, and the lines through it and under it.
private struct MarkLook: Hashable {
    enum Tint: Hashable {
        /// `comment`, `added` and `removed` are the theme's (design/tokens.json); `accent` is its diagrams' accent.
        case comment, added, removed, accent

        var color: NSColor {
            switch self {
            case .comment: return AnnotationStyle.comment
            case .added: return AnnotationStyle.added
            case .removed: return AnnotationStyle.removed
            case .accent: return AnnotationStyle.accent
            }
        }
    }

    struct Paint: Hashable {
        var tint: Tint
        var alpha: CGFloat

        init(_ tint: Tint, _ alpha: CGFloat) {
            self.tint = tint
            self.alpha = alpha
        }

        var color: NSColor { tint.color.withAlphaComponent(alpha) }
    }

    struct Line: Hashable {
        var style: Int
        var paint: Paint
    }

    var background: Paint?
    var strikethrough: Line?
    var underline: Line?

    var attributes: [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [:]
        if let background { attributes[.backgroundColor] = background.color }
        if let strikethrough {
            attributes[.strikethroughStyle] = strikethrough.style
            attributes[.strikethroughColor] = strikethrough.paint.color
        }
        if let underline {
            attributes[.underlineStyle] = underline.style
            attributes[.underlineColor] = underline.paint.color
        }
        return attributes
    }
}

/// The marks in the text, moving for a moment: a new one paints across its words, glows and settles; one
/// rejected or dismissed fades out over the words it was on; one coming into focus or under the mouse
/// strengthens, and weakens again after. Each surface has one, on the window's clock; it says when to draw
/// the marks again.
@MainActor
final class MarkMotion {
    /// The window's clock (set by the annotation UI); without one nothing moves.
    var clock: FrameClock?
    private var arriving: [String: TimeInterval] = [:]

    private struct Leaving {
        let annotation: Annotation
        let range: NSRange
        let start: TimeInterval
    }
    private var leaving: [String: Leaving] = [:]

    /// How strongly an annotation stands out, moving from `from` to `to`.
    private struct Emphasis {
        let from: CGFloat
        let to: CGFloat
        let start: TimeInterval
    }
    private var emphasis: [String: Emphasis] = [:]
    /// Draws the marks again: a frame of the motion.
    var redraw: () -> Void = {}

    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Another file, or another text: nothing carries over.
    func reset() {
        arriving = [:]
        leaving = [:]
        emphasis = [:]
        clock?.stop(self)
    }

    /// `arriving` are new annotations; `leaving` went, each with the range it had in the text, which is still
    /// the same text.
    func begin(arriving ids: Set<String>, leaving gone: [(Annotation, NSRange)]) {
        guard let clock, !(ids.isEmpty && gone.isEmpty) else { return }
        let now = run(clock)
        for id in ids { arriving[id] = now }
        for (annotation, range) in gone where range.length > 0 {
            leaving[annotation.id] = Leaving(annotation: annotation, range: range, start: now)
        }
    }

    /// The annotations in focus or under the mouse are now `ids`: those that came in strengthen, those that
    /// left weaken, from wherever they were.
    func emphasize(_ ids: Set<String>) {
        guard let clock else {
            emphasis = Dictionary(uniqueKeysWithValues: ids.map { ($0, Emphasis(from: 1, to: 1, start: 0)) })
            return
        }
        let targets = Dictionary(
            uniqueKeysWithValues: Set(emphasis.keys).union(ids).map { ($0, CGFloat(ids.contains($0) ? 1 : 0)) }
        )
        guard targets.contains(where: { emphasis[$0.key]?.to != $0.value }) else { return }
        let now = run(clock)
        for (id, target) in targets where emphasis[id]?.to != target {
            emphasis[id] = Emphasis(from: level(id, at: now), to: target, start: now)
        }
    }

    /// How strongly `id` stands out at `now`, 0 to 1.
    private func level(_ id: String, at now: TimeInterval) -> CGFloat {
        guard let move = emphasis[id] else { return 0 }
        let p = CardMotion.easeOut(CardMotion.progress(now - move.start, duration: reduced ? 0 : CardMotion.emphasis))
        return move.from + (move.to - move.from) * CGFloat(p)
    }

    @discardableResult
    private func run(_ clock: FrameClock) -> TimeInterval {
        clock.run(self) { [weak self] in self?.step() ?? false }
    }

    /// A frame: what has finished moving is let go. Returns whether anything still moves.
    private func step() -> Bool {
        guard let now = clock?.now else { return false }
        arriving = arriving.filter { now - $0.value < CardMotion.inkLength(reduced: reduced) }
        leaving = leaving.filter {
            now - $0.value.start < CardMotion.departureLength(accepted: false, reduced: reduced)
        }
        emphasis = emphasis.filter { $0.value.to > 0 || now - $0.value.start < CardMotion.emphasis }
        let moving =
            !arriving.isEmpty || !leaving.isEmpty
            || emphasis.values.contains { now - $0.start < CardMotion.emphasis }
        redraw()
        return moving
    }

    /// The marks as they are at one moment.
    struct Marks {
        /// The pending annotations, with those still fading out.
        var pending: [Annotation]
        /// Where they are; a new one's range is cut to as far as it has painted.
        var ranges: [String: NSRange]
        /// How much each stands out for being in focus or under the mouse.
        var emphasis: [String: CGFloat] = [:]
        /// How strong each is drawn while it comes or goes.
        var strength: [String: CGFloat] = [:]
    }

    /// What to draw now.
    func marks(pending: [Annotation], ranges: [String: NSRange]) -> Marks {
        let now = clock?.now ?? 0
        var marks = Marks(pending: pending, ranges: ranges)
        for (id, start) in arriving {
            let inked = CardMotion.inked(now - start, reduced: reduced)
            marks.strength[id] = CGFloat(inked.strength)
            if let range = ranges[id] {
                marks.ranges[id] = NSRange(
                    location: range.location,
                    length: Int((Double(range.length) * inked.covered).rounded(.up))
                )
            }
        }
        let shown = Set(pending.map(\.id))
        for (id, gone) in leaving where !shown.contains(id) {
            marks.pending.append(gone.annotation)
            marks.ranges[id] = gone.range
            marks.strength[id] = CGFloat(
                CardMotion.departure(now - gone.start, accepted: false, reduced: reduced).alpha
            )
        }
        for id in emphasis.keys { marks.emphasis[id] = level(id, at: now) }
        return marks
    }
}

/// Room after some lines of a text view, for the cards shown under them (View ▸ Comments Inline). The
/// line's fragment is made taller; its text and used rect stay as they are, so nothing is put into
/// the text and what is painted behind the text (which follows the glyphs) does not grow into it.
final class InlineRoom: NSObject, NSLayoutManagerDelegate {
    /// Points to leave after the line that ends with each character: the last character of a row.
    private(set) var room: [Int: CGFloat] = [:]

    /// Points to leave after the line that ends with each character for what is drawn on that line and runs
    /// on past it (a suggestion's text that wraps), before the room for the cards. It counts as the line's.
    private(set) var drawn: [Int: CGFloat] = [:]

    /// Lines of the file that are drawn as a picture (`SourcePictures`): the first line's fragment is as tall as the
    /// picture's room, and the others have none, so the text is there but takes no room.
    struct Swap: Hashable {
        let range: NSRange
        let height: CGFloat
    }
    private(set) var swapped: [Swap] = []
    /// What the lines of a swapped block are left with, so that no line has a height of nothing.
    static let collapsed: CGFloat = 1

    /// The text was replaced: what was kept is about characters that are gone.
    func reset() {
        room = [:]
        drawn = [:]
        swapped = []
    }

    /// Leaves room for `new` pictures instead, and lays out again the blocks that changed. Returns whether anything did.
    @MainActor
    func setSwapped(_ new: [Swap], in textView: NSTextView) -> Bool {
        guard new != swapped else { return false }
        let length = (textView.string as NSString).length
        for swap in Set(swapped).symmetricDifference(new) where swap.range.upperBound <= length {
            textView.layoutManager?.invalidateLayout(forCharacterRange: swap.range, actualCharacterRange: nil)
        }
        swapped = new
        return true
    }

    /// Leaves `new` instead, and lays out again the rows that changed. Returns whether anything did.
    /// A room that moved by less than a hundredth of a point has not: while a card opens or folds the rooms
    /// are fractional, and the room under a row below one of them, worked out again from where the text
    /// went, can differ in its last digits each time, which would lay the text out again for ever.
    @MainActor
    func set(_ new: [Int: CGFloat], in textView: NSTextView) -> Bool {
        Self.replace(&room, with: new, in: textView)
    }

    /// Leaves `new` after lines for what is drawn on them, as `set` does for the cards.
    @MainActor
    func setDrawn(_ new: [Int: CGFloat], in textView: NSTextView) -> Bool {
        Self.replace(&drawn, with: new, in: textView)
    }

    @MainActor
    private static func replace(_ table: inout [Int: CGFloat], with new: [Int: CGFloat], in textView: NSTextView)
        -> Bool
    {
        let new = new.filter { $0.value > 0 }
        func same(_ a: CGFloat?, _ b: CGFloat?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return abs(a - b) < 0.01
        }
        let changed = Set(table.keys).union(new.keys).filter { !same(table[$0], new[$0]) }
        guard !changed.isEmpty else { return false }
        table = new
        let text = textView.string as NSString
        for end in changed where end < text.length {
            textView.layoutManager?.invalidateLayout(
                forCharacterRange: text.paragraphRange(for: NSRange(location: end, length: 0)),
                actualCharacterRange: nil
            )
        }
        return true
    }

    /// The line fragment holding `glyph` without the room after it: where the line's text is. What is drawn
    /// for a line (a suggestion's text, the insert marker, the caret's band) keeps to it; the whole fragment
    /// runs on under the cards.
    func line(forGlyphAt glyph: Int, in layoutManager: NSLayoutManager) -> NSRect {
        var glyphs = NSRange()
        var line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard characters.length > 0 else { return line }
        line.size.height -= (room[characters.upperBound - 1] ?? 0) + (drawn[characters.upperBound - 1] ?? 0)
        return line
    }

    /// The text was edited: the rows move with it, as the annotations do.
    func shift(_ map: (Int) -> Int) {
        room = Dictionary(room.map { (map($0.key), $0.value) }, uniquingKeysWith: max)
        drawn = Dictionary(drawn.map { (map($0.key), $0.value) }, uniquingKeysWith: max)
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard !room.isEmpty || !drawn.isEmpty || !swapped.isEmpty, glyphRange.length > 0 else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard characters.length > 0 else { return false }
        if let swap = swapped.first(where: { NSLocationInRange(characters.location, $0.range) }) {
            let height = characters.location == swap.range.location ? swap.height : Self.collapsed
            lineFragmentRect.pointee.size.height = height
            lineFragmentUsedRect.pointee.size.height = min(lineFragmentUsedRect.pointee.size.height, height)
            baselineOffset.pointee = min(baselineOffset.pointee, height)
            return true
        }
        let end = characters.upperBound - 1
        guard room[end] != nil || drawn[end] != nil else { return false }
        // Only the fragment grows: the used rect is what the marks' tint fills, and it stays on the text.
        lineFragmentRect.pointee.size.height += (room[end] ?? 0) + (drawn[end] ?? 0)
        return true
    }
}
