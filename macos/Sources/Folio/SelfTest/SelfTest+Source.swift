import AppKit
import FolioKit

/// The source editor: its annotation UI, saving, outside changes and formatting.
extension SelfTest {
    /// Opening the source from the menu, typing, Undo, copy and paste, the CLI's annotations in the
    /// source, accepting there, and the preview picking up what was done. Starts in the preview and ends in it.
    func sourceEditingChecks() async {
        replaceSidecar([])
        replaceFile(fixture)
        _ = await until {
            self.previewText.contains("The last paragraph.") && self.controller.currentStore.annotations.isEmpty
        }
        if controller.commentsOn {
            send("toggleComments:")
            _ = await until { !self.controller.commentsOn && self.controller.scrollHost.paneWidth == 0 }
        }

        // The View menu switches to the source editor.
        send("toggleSource:")
        await check("the source editor opens from the menu and the toolbar follows") {
            let shown = await self.until {
                self.controller.sourceOn && !self.sourceView.isHidden && self.sourceView.window != nil
                    && self.previewView.isHidden
            }
            return shown && self.sourceText.contains("The last paragraph.")
        }
        await check("the source text starts close under the title bar") {
            guard let layout = self.sourceView.textView.layoutManager else { return false }
            let top =
                layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
                + self.sourceView.textView.textContainerOrigin.y
            return top < 40
        }
        await check("the source is highlighted: a heading is heavier than the text") {
            let storage = self.sourceView.textView.textStorage!
            let heading = storage.attribute(.font, at: 4, effectiveRange: nil) as? NSFont
            let plain = storage.attribute(.font, at: storage.length - 4, effectiveRange: nil) as? NSFont
            return heading != nil && heading != plain
        }

        // Typing is saved to the file.
        controller.window?.makeFirstResponder(sourceView.textView)
        sourceView.textView.insertText("ZZ", replacementRange: NSRange(location: 0, length: 0))
        await check("typing reaches the editor") { self.sourceText.hasPrefix("ZZ") }
        await check("typing is written to the file") { await self.until { self.disk().contains("ZZ") } }

        // Edit menu actions go through the responder chain, as the menu items do.
        send("undoEdit:")
        await check("undo from the Edit menu") { await self.until { !self.sourceText.contains("ZZ") } }
        await check("undo is written to the file") { await self.until { !self.disk().contains("ZZ") } }
        send("redoEdit:")
        await check("redo from the Edit menu") { await self.until { self.sourceText.contains("ZZ") } }

        NSPasteboard.general.clearContents()
        send("selectAll:")
        send("copy:")
        await check("copy puts the document on the pasteboard") {
            await self.until { NSPasteboard.general.string(forType: .string)?.contains("The last paragraph.") == true }
        }
        sourceView.textView.deleteBackward(nil)
        await check("selection deleted") { !self.sourceText.contains("The last paragraph.") }
        send("paste:")
        await check("paste restores the document") {
            await self.until { self.sourceText.contains("The last paragraph.") }
        }
        await check("the restored document is on disk") {
            await self.until { self.disk().contains("The last paragraph.") }
        }

        // ⌘B and ⌘I wrap the selection in the markdown marks, and unwrap it again.
        await sourceFormattingChecks()

        // An agent annotates through the CLI; the app has to notice. The View menu opens the comments pane.
        send("toggleComments:")
        await check("the toolbar follows the comments toggle") { await self.until { self.controller.commentsOn } }
        await check("the comments pane slides open") { await self.until { self.controller.scrollHost.paneWidth > 300 } }
        // Closing and opening again, sampling the width on the way: it passes through in-between values.
        await check("the comments pane animates when it closes and opens, rather than jumping") {
            // Samples until the pane has settled (or 2 s). The animation keeps real time, so a runner that stalls for
            // its 0.25 s shows nothing in between: tried again then. A pane that jumps does so every time.
            @MainActor func sampleWidths(until settled: (Double) -> Bool) async -> [Double] {
                var widths: [Double] = []
                let deadline = Date().addingTimeInterval(2)
                while Date() < deadline {
                    widths.append(Double(self.controller.scrollHost.paneWidth))
                    if settled(widths.last!) { break }
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                return widths
            }
            let between = { (w: [Double]) in w.contains { $0 > 15 && $0 < 290 } }
            for _ in 1...3 {
                self.send("toggleComments:")
                let closing = await sampleWidths { $0 < 5 }
                self.send("toggleComments:")
                let opening = await sampleWidths { $0 > 300 }
                guard (closing.last ?? 999) < 5, (opening.last ?? 0) > 300 else {
                    print("    the pane did not settle: closing \(closing), opening \(opening)")
                    return false
                }
                if between(closing) && between(opening) { return true }
                print("    pane widths closing \(closing), opening \(opening)")
            }
            return false
        }
        await check("the toolbar follows the pane after the animation test") {
            await self.until { self.controller.commentsOn }
        }
        let replaceCLI = cli([
            "annotate", name, "--kind", "replace",
            "--context-before", "Natural wine is made with ", "--target", "minimal intervention",
            "--replacement", "no additives", "--author", "agent", "--source", "agent",
        ])
        await check("folio annotate succeeds") { replaceCLI.status == 0 }
        await check("the CLI's annotation appears in the app without a reload") {
            await self.until { self.pane.cards.count == 1 }
        }
        // In the window is not the same as in the model: the card has to have a size and sit inside it.
        await check("the card is visible in the comments pane of the source view") {
            await self.until { self.visibleCards().count == 1 }
        }
        await check("the source marks the annotated text: struck through and tinted") {
            await self.until {
                let text = self.sourceText as NSString
                let range = text.range(of: "minimal intervention")
                guard range.location != NSNotFound, let layout = self.sourceView.textView.layoutManager else {
                    return false
                }
                let strike = layout.temporaryAttribute(
                    .strikethroughStyle,
                    atCharacterIndex: range.location,
                    effectiveRange: nil
                )
                return strike != nil
            }
        }
        await check("the comments icon counts the pending annotations") {
            await self.until { self.controller.pendingCount == 1 }
        }

        // An agent replies to an existing annotation by rewriting the sidecar (temp file, rename).
        let sidecarURL = controller.files.sidecar
        if let data = try? Data(contentsOf: sidecarURL),
            var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            var anns = obj["annotations"] as? [[String: Any]], !anns.isEmpty
        {
            anns[0]["replies"] = [
                [
                    "id": "reply-selftest", "author": "agent", "source": "agent",
                    "body": "Reply from the agent", "created": "2026-01-02T00:00:00Z",
                ]
            ]
            obj["annotations"] = anns
            let tmp = sidecarURL.deletingLastPathComponent().appendingPathComponent("incoming-sidecar.tmp")
            try? JSONSerialization.data(withJSONObject: obj).write(to: tmp)
            _ = try? FileManager.default.replaceItemAt(sidecarURL, withItemAt: tmp)
        }
        await check("an agent's reply to an existing annotation appears without a reload") {
            await self.until(seconds: 8) {
                self.pane.cards.values.first?.annotation.replies?.first?.body == "Reply from the agent"
            }
        }

        // Accept in source mode: Rust patches the file, and the source follows it.
        press("accept", inCardOf: pane.cards.keys.first)
        await check("accepting in source mode patches the file") {
            await self.until { self.disk().contains("made with no additives in both") }
        }
        await check("the source shows the accepted text") {
            await self.until { self.sourceText.contains("made with no additives in both") }
        }
        await check("the CLI sees the annotation as resolved") {
            await self.until { self.pendingFromCLI() == 0 }
        }

        // Back in the preview, which picks up what was typed and accepted in the source.
        send("toggleSource:")
        await check("the toolbar follows the source toggle") { await self.until { !self.controller.sourceOn } }
        await check("the preview picked up what was typed and accepted in the source") {
            await self.until { self.previewText.contains("made with no additives in both") }
        }

        // Accept in the preview is the app's own card (Rust anchors and patches).
        let secondCLI = cli([
            "annotate", name, "--kind", "replace",
            "--context-before", "in both the vineyard and the ", "--target", "cellar",
            "--replacement", "cave", "--author", "agent", "--source", "agent",
        ])
        await check("second annotation added from the CLI") { secondCLI.status == 0 }
        await check("it appears in the comments pane of the preview, on screen") {
            await self.until(seconds: 8) { self.visibleCards().count == 1 && self.pane.anchors.count == 1 }
        }
        press("accept", inCardOf: pane.cards.keys.first)
        await check("accepting patches the file") {
            await self.until { self.disk().contains("vineyard and the cave.") }
        }
        await check("accepting shows a toast") { self.pane.toastMessage == "Accepted replace" }
        await check("the preview reloads the patched text") {
            await self.until { self.previewText.contains("vineyard and the cave.") }
        }
        await check("the CLI sees both annotations resolved") { await self.until { self.pendingFromCLI() == 0 } }

        // The comments pane is open in the preview; switching to the source view must keep it.
        let thirdCLI = cli([
            "annotate", name, "--kind", "comment", "--context-before", "The last ", "--target", "paragraph",
            "--comment", "Pane in source", "--author", "agent", "--source", "agent",
        ])
        await check("a comment added from the CLI shows in the preview pane") {
            let shown = await self.until(seconds: 8) { self.visibleCards().count == 1 }
            return thirdCLI.status == 0 && shown
        }
        send("toggleSource:")
        await check("the card is visible in the comments pane after switching to the source view") {
            await self.until(seconds: 8) {
                self.controller.sourceOn && self.visibleCards().count == 1 && self.pane.anchorsKnown
            }
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-after-preview.png")
        }
        send("toggleSource:")
        _ = await until(seconds: 8) { !self.controller.sourceOn && self.pane.anchorsKnown }

        // Another program replaces the file the way agents do: write a temp file, rename over it.
        replaceFile(disk() + "\nAdded by another program.\n")
        await check("an atomic replace from outside reloads the preview") {
            await self.until(seconds: 8) { self.previewText.contains("Added by another program.") }
        }
        replaceSidecar([])
    }

    /// A folder with `files` (their text by name), committed in a real repository of its own; nil when that fails.
    func committedFolder(_ files: [String: String], git: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-selftest-\(UUID().uuidString)").resolvingSymlinksInPath()
        dirs.append(folder)
        func runGit(_ arguments: [String]) -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: git)
            process.arguments =
                [
                    "-C", folder.path, "-c", "user.name=Folio", "-c", "user.email=selftest@folio.invalid", "-c",
                    "commit.gpgsign=false",
                ]
                + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in files {
                try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        } catch { return nil }
        let committed = runGit(["init", "-q"]) && runGit(["add", "."]) && runGit(["commit", "-q", "-m", "start"])
        return committed ? folder : nil
    }

    /// `text` in a file called `name`, committed as `committedFolder` does; nil when that fails.
    private func committedFile(_ name: String, _ text: String, git: String) -> URL? {
        committedFolder([name: text], git: git)?.appendingPathComponent(name)
    }

    /// The change marks: a file in a real repository of its own, committed, then typed in. Skipped with a
    /// note where there is no git.
    func changeMarkChecks() async {
        guard let git = GitBinary.find(exists: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            print("SKIP  the change marks: no git (Homebrew's or Apple's developer tools)")
            return
        }
        guard let file = committedFile("changes.md", "# Changes\n\nOne.\n\nTwo.\n", git: git),
            let window = await app.openForSelfTest(file)
        else {
            report("a committed file opens for the change marks", false)
            return
        }
        window.setMode(.source)
        let source = window.scrollHost.source
        await check("a file as committed has no change marks") {
            await self.until { window.sourceOn && source.textView.string.contains("Two.") }
                && source.changes.changes.isEmpty
        }
        source.textView.insertText("A new line.\n", replacementRange: NSRange(location: 0, length: 0))
        await check("a line typed is marked added") {
            await self.until { source.changes.change(onLine: 0)?.kind == .added }
        }
        let two = (source.textView.string as NSString).range(of: "Two.")
        source.textView.insertText("Three.", replacementRange: two)
        await check("a line edited is marked changed, and Next Change goes to it") {
            let line = LineChanges.lines(source.textView.string).firstIndex { $0 == "Three." } ?? -1
            let marked = await self.until { source.changes.change(onLine: line)?.kind == .changed }
            source.textView.setSelectedRange(NSRange(location: 0, length: 0))
            window.nextChange(nil)
            let caret = (source.textView.string as NSString).range(of: "Three.").location
            return marked && source.textView.selectedRange().location == caret
        }
        let preview = window.scrollHost.preview
        await check("the change Next Change opened shows what was committed, in the source and then in the preview") {
            let inSource = source.textView.removedBlocks.contains { $0.lines == ["Two."] }
            window.setMode(.preview)
            return await self.until { !window.sourceOn && preview.textView.string.contains("Two") } && inSource
        }
        await check("Show All Changes in the preview, chosen again, hides them in the source too") {
            window.toggleAllChanges(nil)
            let shown = preview.textView.string.contains("Two")
            window.toggleAllChanges(nil)
            let hidden = !preview.textView.string.contains("Two")
            window.setMode(.source)
            return await self.until { window.sourceOn } && shown && hidden && source.textView.removedBlocks.isEmpty
        }
        source.flushSave()
        (window.document as? NSDocument)?.close()
        await changeBelowPictureChecks(git: git)
    }

    /// Next Change, and going to a passage or an annotation, from the line of an image taller than the window: the image
    /// folds back into its picture as the caret leaves, which moves the text below it far down, and the window and the
    /// Comment button have to follow.
    private func changeBelowPictureChecks(git: String) async {
        let text = "# Jars\n\n![A tall jar](tall.png)\n\nThe skins stay in for weeks.\n"
        let tall = NSImage(size: NSSize(width: 100, height: 3000), flipped: false) { rect in
            NSColor(calibratedRed: 0.63, green: 0.44, blue: 0.31, alpha: 1).setFill()
            rect.fill()
            return true
        }
        guard let file = committedFile("below.md", text, git: git),
            let png = tall.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(
                using: .png,
                properties: [:]
            ),
            (try? png.write(to: file.deletingLastPathComponent().appendingPathComponent("tall.png"))) != nil,
            (try? text.replacingOccurrences(of: "weeks", with: "months").write(
                to: file,
                atomically: true,
                encoding: .utf8
            )) != nil,
            let window = await app.openForSelfTest(file)
        else {
            report("a file with a change below an image opens", false)
            return
        }
        window.setMode(.source)
        let source = window.scrollHost.source
        let view = source.textView
        await check("an image above a change is drawn in the source") {
            await self.until { window.sourceOn && view.swapped.count == 1 && source.changes.changes.count == 1 }
        }
        let string = view.string as NSString
        let image = NSRange(location: string.range(of: "![A tall").location, length: 0)
        let below = string.range(of: "The skins").location
        /// Whether the image is a picture again, and the text below it is selected and on screen.
        func showsBelow() -> Bool {
            guard let spot = TextSurface.position(of: below, in: view) else { return false }
            let visible = window.scrollHost.visibleDocumentRect
            return view.swapped.count == 1 && view.selectedRange().location == below
                && CGFloat(spot.top) >= visible.minY && CGFloat(spot.bottom) <= visible.maxY
        }
        view.setSelectedRange(image)
        await check("Next Change from the line of a tall image shows the change below it") {
            let unfolded = view.swapped.isEmpty
            window.nextChange(nil)
            return unfolded && showsBelow()
        }
        view.setSelectedRange(image)
        window.scrollHost.scroll(toFraction: 0)
        await check("going to a passage from the line of a tall image shows the passage below it") {
            let unfolded = view.swapped.isEmpty
            return window.annotations.reveal(passage: "The skins stay", before: "") && unfolded && showsBelow()
        }
        await check("the Comment button is above the passage, where it is now") {
            guard let spot = TextSurface.position(of: below, in: view), let button = window.annotations.adderFrame
            else {
                return false
            }
            return button.maxY <= CGFloat(spot.top) && button.maxY > CGFloat(spot.top) - 20
        }
        let added = cli(
            ["annotate", file.lastPathComponent, "--kind", "comment", "--context-before", "", "--target", "The skins"]
                + ["--comment", "How long?", "--author", "agent", "--source", "agent"],
            in: file.deletingLastPathComponent()
        )
        await check("an annotation below the image is placed in the source") {
            let placed = await self.until { window.annotations.anchors.count == 1 }
            return added.status == 0 && placed
        }
        view.setSelectedRange(image)
        window.scrollHost.scroll(toFraction: 0)
        await check("going to an annotation from the line of a tall image shows the annotation below it") {
            guard let id = window.annotations.anchors.keys.first else { return false }
            let unfolded = view.swapped.isEmpty
            return window.annotations.reveal(annotation: id) && unfolded && showsBelow()
        }
        source.flushSave()
        (window.document as? NSDocument)?.close()
    }

    /// Diagrams and images in the source are pictures in place of their lines until the caret goes into them.
    func sourcePictureChecks() async {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-selftest-\(UUID().uuidString)").resolvingSymlinksInPath()
        dirs.append(folder)
        let jar = NSImage(size: NSSize(width: 240, height: 110), flipped: false) { rect in
            NSColor(calibratedRed: 0.91, green: 0.89, blue: 0.84, alpha: 1).setFill()
            rect.fill()
            NSColor(calibratedRed: 0.63, green: 0.44, blue: 0.31, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 80, y: 10, width: 70, height: 80)).fill()
            return true
        }
        let file = folder.appendingPathComponent("pictures.md")
        let text =
            "# Fermentation\n\nWild yeast starts the ferment.\n\n```mermaid\nflowchart LR\n  A[Grapes] --> B[Crush]\n  B --> C[Wine]\n```\n\n![Qvevri in the cellar](jar.png)\n\nThe skins stay in for weeks.\n"
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
            let png = jar.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(
                using: .png,
                properties: [:]
            ),
            (try? png.write(to: folder.appendingPathComponent("jar.png"))) != nil,
            (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil,
            let window = await app.openForSelfTest(file)
        else {
            report("a file with a diagram and an image opens for the source pictures", false)
            return
        }
        window.setMode(.source)
        let source = window.scrollHost.source
        let view = source.textView
        await check("a diagram and an image in the source are drawn in place of their lines") {
            await self.until { window.sourceOn && view.swapped.count == 2 }
        }
        let string = view.string as NSString
        let fence = string.range(of: "```mermaid")
        let lines = string.range(of: "  A[Grapes]")
        await check("the lines of a picture take no room: the first has the picture's, the others next to none") {
            guard let layout = view.layoutManager, let swap = view.swapped.first else { return false }
            let first = layout.lineFragmentRect(
                forGlyphAt: layout.glyphIndexForCharacter(at: fence.location),
                effectiveRange: nil
            )
            let second = layout.lineFragmentRect(
                forGlyphAt: layout.glyphIndexForCharacter(at: lines.location),
                effectiveRange: nil
            )
            return abs(first.height - swap.fit.slot) < 0.5 && second.height <= InlineRoom.collapsed
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-pictures.png", of: window)
        }
        window.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: lines.location + 3, length: 0))
        await check("the caret in a diagram gives its lines back, and the image stays") {
            await self.until { view.swapped.count == 1 && view.swapped.first?.diagram == false }
                && {
                    guard let layout = view.layoutManager else { return false }
                    return layout.lineFragmentRect(
                        forGlyphAt: layout.glyphIndexForCharacter(at: lines.location),
                        effectiveRange: nil
                    ).height > 8
                }()
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-picture-open.png", of: window)
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await check("the caret leaving puts the picture back") { await self.until { view.swapped.count == 2 } }
        let theme = AppConfig.theme
        window.window?.appearance = NSAppearance(named: .aqua)
        SettingsWindowController.apply(theme: Theme.named("solarized"))
        await check("the hint over a picture is on the theme's paper") {
            await self.until {
                guard let layout = view.layoutManager, let container = view.textContainer,
                    let image = view.swapped.first(where: { !$0.diagram })
                else { return false }
                let slot = layout.lineFragmentRect(
                    forGlyphAt: layout.glyphIndexForCharacter(at: image.range.location),
                    effectiveRange: nil
                )
                // In the hint, right of its words: it is 6 points in from the picture's top right corner.
                let point = NSPoint(
                    x: view.textContainerOrigin.x + container.lineFragmentPadding + image.fit.size.width - 10,
                    y: view.textContainerOrigin.y + slot.minY + SourcePictures.Fit.margin + 16
                )
                guard
                    let moved = NSEvent.mouseEvent(
                        with: .mouseMoved,
                        location: view.convert(point, to: nil),
                        modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.window?.windowNumber ?? 0,
                        context: nil,
                        eventNumber: 0,
                        clickCount: 0,
                        pressure: 0
                    )
                else { return false }
                view.mouseMoved(with: moved)
                return self.isSolarizedPaper(at: point, in: view)
            }
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-picture-hint.png", of: window)
        }
        SettingsWindowController.apply(theme: theme)
        window.window?.appearance = nil
        view.setSelectedRange(NSRange(location: string.range(of: "![Qvevri").location, length: 0))
        await check("the caret on an image line gives its text back") {
            await self.until { view.swapped.count == 1 && view.swapped.first?.diagram == true }
        }
        source.flushSave()
        (window.document as? NSDocument)?.close()
    }

    /// Whether `view` draws Solarized's light paper at `point`, #fdf6e3: warm, where the system's text background is
    /// white.
    private func isSolarizedPaper(at point: NSPoint, in view: NSView) -> Bool {
        let area = NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return false }
        view.cacheDisplay(in: area, to: rep)
        guard let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) else {
            return false
        }
        return color.redComponent > 0.97 && color.blueComponent > 0.85 && color.blueComponent < 0.93
    }

    /// The annotation UI in the source: the marks on the text, ranges that follow the text as it is
    /// edited, clicks, ⌃J/⌃K, the Comment button and form, Undo in order, and the file changing underneath.
    func sourceAnnotationChecks() async {
        replaceSidecar([])
        _ = await until { self.controller.currentStore.annotations.isEmpty }
        if !controller.commentsOn { send("toggleComments:") }
        _ = await until { self.controller.commentsOn && self.controller.scrollHost.paneWidth > 300 }
        send("toggleSource:")
        _ = await until { self.controller.sourceOn && !self.sourceView.isHidden }
        let textView = sourceView.textView
        controller.window?.makeFirstResponder(textView)

        for args in [
            [
                "--kind", "comment", "--context-before", "Natural wine is made with ", "--target", "no additives",
                "--comment", "Sourced?",
            ],
            [
                "--kind", "replace", "--context-before", "in both the ", "--target", "orchard", "--replacement",
                "vineyard",
            ],
            ["--kind", "delete", "--context-before", "orchard and the ", "--target", "cave"],
            ["--kind", "highlight", "--context-before", "The last ", "--target", "paragraph"],
            ["--kind", "insert", "--context-before", "The last paragraph", "--replacement", " (end)"],
        ] { _ = cli(["annotate", name] + args + ["--author", "agent", "--source", "agent"]) }
        await check("every kind of annotation is anchored in the source, with a card in the pane") {
            await self.until(seconds: 10) {
                self.visibleCards().count == 5 && self.sourceView.ranges.count == 5 && self.pane.anchors.count == 5
            }
        }

        func attribute(_ key: NSAttributedString.Key, at index: Int) -> Any? {
            textView.layoutManager?.temporaryAttribute(key, atCharacterIndex: index, effectiveRange: nil)
        }
        func range(of kind: String) -> NSRange? {
            guard
                let annotation = self.controller.currentStore.pending.first(where: {
                    $0.kind == AnnotationKind(name: kind)
                })
            else {
                return nil
            }
            return self.sourceView.ranges[annotation.id]
        }
        await check(
            "comments and highlights are tinted, replaced and deleted text struck through, a deletion underlined too"
        ) {
            guard let comment = range(of: "comment"), let highlight = range(of: "highlight"),
                let replace = range(of: "replace"), let delete = range(of: "delete")
            else { return false }
            return attribute(.backgroundColor, at: comment.location) != nil
                && attribute(.strikethroughStyle, at: comment.location) == nil
                && attribute(.backgroundColor, at: highlight.location) != nil
                && attribute(.strikethroughStyle, at: replace.location) != nil
                && attribute(.underlineStyle, at: replace.location) == nil
                && attribute(.strikethroughStyle, at: delete.location) != nil
                && attribute(.underlineStyle, at: delete.location) != nil
        }
        await check("an insertion is marked at its place") {
            guard let insert = range(of: "insert") else { return false }
            return textView.insertPoints == [insert.location]
        }
        await check("the suggested text of a replacement and an insertion is shown at its place") {
            guard let replace = range(of: "replace"), let insert = range(of: "insert") else { return false }
            let shown = textView.suggestions.map { "\($0.at):\($0.text)" }
            return shown.contains("\(replace.upperBound):vineyard") && shown.contains("\(insert.location): (end)")
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-suggestions.png")
        }
        let theme = AppConfig.theme
        controller.window?.appearance = NSAppearance(named: .aqua)
        SettingsWindowController.apply(theme: Theme.named("solarized"))
        await check("the suggested text is on the theme's paper") {
            guard let suggestion = textView.suggestions.first, let box = textView.box(for: suggestion) else {
                return false
            }
            return self.isSolarizedPaper(at: NSPoint(x: box.maxX - 1, y: box.minY + 1), in: textView)
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-suggestions-solarized.png")
        }
        SettingsWindowController.apply(theme: theme)
        controller.window?.appearance = nil
        await check("each range is the text the annotation is about") {
            let text = self.sourceText as NSString
            guard let comment = range(of: "comment"), let delete = range(of: "delete"),
                let highlight = range(of: "highlight")
            else {
                return false
            }
            return text.substring(with: comment) == "no additives" && text.substring(with: delete) == "cave"
                && text.substring(with: highlight) == "paragraph"
        }

        // Typing earlier in the text moves the annotations with the words they are about.
        let before = range(of: "comment")
        textView.insertText("XX", replacementRange: NSRange(location: 0, length: 0))
        await check("typing before an annotation moves its range along, and the card follows its line") {
            guard let before, let after = range(of: "comment") else { return false }
            let text = self.sourceText as NSString
            return after.location == before.location + 2 && text.substring(with: after) == "no additives"
        }
        textView.insertText("", replacementRange: NSRange(location: 0, length: 2))

        // Click on annotated text focuses its annotation; with the pane closed its card opens beside it.
        let commentID = controller.currentStore.pending.first { $0.kind == .comment }?.id ?? ""
        if let comment = range(of: "comment") { textView.onClick?(comment.location + 2) }
        await check("a click on annotated text focuses its card") { self.pane.focusedID == commentID }
        textView.onClick?(0)
        await check("a click on plain text clears the focus") { self.pane.focusedID == nil }

        // ⌃J walks to the next annotation, putting the caret at its start.
        await check("⌃J focuses the first annotation and puts the caret at its start, ⌃K goes back round to the last") {
            let first = self.pane.handleKey(self.keyEvent("j", .control, code: 38))
            let firstRange = self.sourceView.ranges[self.pane.focusedID ?? ""]
            let caret = textView.selectedRange().location
            let wrapped = self.pane.handleKey(self.keyEvent("k", .control, code: 40))
            return first && firstRange != nil && caret == firstRange?.location && wrapped && self.pane.focusedID != nil
        }
        textView.onClick?(0)

        // The Comment button and form work on the source as they do in the preview.
        await commentFormChecks(inSource: true)
        if !controller.commentsOn {
            send("toggleComments:")
            _ = await until { self.controller.commentsOn && self.controller.scrollHost.paneWidth > 300 }
        }

        // Undo goes back through typing and annotation actions in the order they happened.
        // (A comment's check button dismisses it, which is an action that can be undone.)
        let toDismiss = controller.currentStore.pending.first { $0.kind == .comment && $0.author == "agent" }?.id ?? ""
        controller.window?.makeFirstResponder(textView)
        press("accept", inCardOf: toDismiss)
        _ = await until { self.controller.currentStore.annotation(toDismiss)?.resolved == true }
        // The history groups by run-loop turn and the test never leaves its turn, so it ends each
        // action's group itself, as the reader's events would.
        let history = textView.history
        history.groupsByEvent = false
        while history.groupingLevel > 0 { history.endUndoGrouping() }
        history.beginUndoGrouping()
        textView.insertText("QZ", replacementRange: NSRange(location: 0, length: 0))
        history.endUndoGrouping()
        history.groupsByEvent = true
        try? await Task.sleep(nanoseconds: 100_000_000)
        send("undoEdit:")
        await check("Undo takes the typing back first") {
            !self.sourceText.hasPrefix("QZ") && self.controller.currentStore.annotation(toDismiss)?.resolved == true
        }
        send("undoEdit:")
        await check("and then the annotation action, in the same history") {
            await self.until { self.controller.currentStore.annotation(toDismiss)?.resolved == false }
        }

        // The file changing underneath: followed when nothing is waiting to be saved, not otherwise.
        _ = await until(seconds: 5) { !self.sourceView.hasUnsavedEdits }
        replaceFile(disk() + "\nAdded under the source.\n")
        await check("the source follows a change to the file") {
            await self.until(seconds: 8) { self.sourceText.contains("Added under the source.") }
        }
        await check("its annotations are anchored again in the new text") {
            await self.until {
                let pending = self.controller.currentStore.pending.count
                return pending > 0 && self.sourceView.ranges.count == pending
            }
        }
        // A change to the file while typing waits to be saved: the reader is asked which to keep.
        textView.insertText("LOCAL", replacementRange: NSRange(location: 0, length: 0))
        replaceFile("# Replaced while typing\n")
        await check("a change to the file while typing waits to be saved asks which to keep, and overwrites neither") {
            await self.until(seconds: 3) { self.controller.window?.attachedSheet != nil }
                && self.disk() == "# Replaced while typing\n" && self.sourceText.hasPrefix("LOCAL")
        }
        await check("Keep Mine writes the typing over the change") {
            self.pressSheetButton("Keep Mine")
            return await self.until { self.disk().hasPrefix("LOCAL") && self.sourceText.hasPrefix("LOCAL") }
        }
        textView.insertText("MINE", replacementRange: NSRange(location: 0, length: 0))
        replaceFile("# Replaced again\n")
        _ = await until(seconds: 3) { self.controller.window?.attachedSheet != nil }
        await check("Use the File drops the typing and shows the file") {
            self.pressSheetButton("Use the File")
            return await self.until { self.sourceText == "# Replaced again\n" && self.disk() == "# Replaced again\n" }
                && !self.sourceView.hasUnsavedEdits
        }
        replaceFile(sourceText)

        // Accept saves the typing first. When that has to ask, nothing is accepted: neither answer loses it.
        replaceFile("# Save first\n\nA word to change.\n")
        var unsaved = commentJSON("unsaved", before: "A ", target: "word")
        unsaved["kind"] = "replace"
        unsaved["replacement"] = "phrase"
        replaceSidecar([unsaved])
        _ = await until(seconds: 8) { self.sourceView.ranges["unsaved"] != nil && self.pane.cards["unsaved"] != nil }
        textView.insertText("TYPED ", replacementRange: NSRange(location: 0, length: 0))
        let agentsText = "# Save first\n\nA word to change, says an agent.\n"
        replaceFile(agentsText)
        press("accept", inCardOf: "unsaved")
        await check("Accept with typing that cannot be saved asks which to keep, and accepts nothing") {
            await self.until(seconds: 3) { self.controller.window?.attachedSheet != nil }
                && self.disk() == agentsText && self.controller.currentStore.annotation("unsaved")?.resolved == false
        }
        pressSheetButton("Keep Mine")
        _ = await until { self.disk().hasPrefix("TYPED") && self.controller.window?.attachedSheet == nil }
        press("accept", inCardOf: "unsaved")
        await check("and after the answer the suggestion can be accepted") {
            await self.until {
                self.disk() == "TYPED # Save first\n\nA phrase to change.\n"
                    && self.controller.currentStore.annotation("unsaved")?.resolved == true
            }
        }
        replaceSidecar([])
        replaceFile("# Replaced again\n")
        _ = await until(seconds: 8) { self.sourceText == "# Replaced again\n" }

        await check("the line numbers count the lines of the file") {
            let newlines = self.sourceText.filter { $0 == "\n" }.count
            return self.sourceView.lineStartsForTest.count == newlines + 1
        }

        // A comment made on marked-up text is anchored by the rendered words, as agents and the preview do.
        _ = await until(seconds: 5) { !self.sourceView.hasUnsavedEdits }
        let plain = disk()
        replaceFile("# Heading\n\nThe 🎉 **target** sentence here.\n")
        _ = await until(seconds: 8) { self.sourceText.contains("**target**") }
        let marked = (sourceText as NSString).range(of: "**target**")
        textView.setSelectedRange(marked)
        await check("a selection of marked-up text is reported as rendered words, without the syntax") {
            await self.until(seconds: 5) { self.pane.selection?.target == "target" }
                && self.pane.selection?.contextBefore == "HeadingThe 🎉 "
        }
        await check("an annotation written with those words is found in the source, on the same text") {
            guard let selection = self.pane.selection else { return false }
            self.replaceSidecar([self.commentJSON("md1", before: selection.contextBefore, target: selection.target)])
            return await self.until(seconds: 8) {
                guard let range = self.sourceView.ranges["md1"] else { return false }
                return (self.sourceText as NSString).substring(with: range) == "target"
            }
        }
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        replaceSidecar([])
        replaceFile(plain)
        _ = await until(seconds: 8) { self.sourceText == plain }

        // A save that fails is shown, and the typing stays: not replaced, not left behind by the preview.
        _ = await until(seconds: 5) { !self.sourceView.hasUnsavedEdits }
        let saved = disk()
        try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        textView.insertText("UNWRITTEN", replacementRange: NSRange(location: 0, length: 0))
        await check("a save that fails is shown, and the typing stays unsaved") {
            await self.until(seconds: 3) { self.controller.window?.attachedSheet != nil }
                && self.sourceView.hasUnsavedEdits && self.disk() == saved
        }
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
        send("toggleSource:")
        try? await Task.sleep(nanoseconds: 500_000_000)
        await check("the preview does not open while the typing is not saved") {
            self.controller.sourceOn && self.controller.window?.attachedSheet != nil
        }
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        replaceFile("# Changed while the save failed\n")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await check("a change to the file does not replace typing whose save failed") {
            self.sourceText.hasPrefix("UNWRITTEN")
        }
        await check("the next save asks about the change, and Keep Mine writes the typing") {
            guard !self.sourceView.flushSave(), self.controller.window?.attachedSheet != nil else { return false }
            self.pressSheetButton("Keep Mine")
            return await self.until { self.disk().hasPrefix("UNWRITTEN") }
        }
        replaceFile(saved)

        // A suggestion too long for its line wraps at the text's edge, and the text after it moves down for it.
        replaceSidecar([])
        replaceFile("# Wrap\n\nThe last paragraph.\n\nThe text after it.\n")
        _ = await until { self.sourceText.contains("The text after it.") }
        _ = cli([
            "annotate", name, "--kind", "replace", "--context-before", "The last ", "--target", "paragraph",
            "--replacement", String(repeating: "wrapping suggestion ", count: 20), "--author", "agent", "--source",
            "agent",
        ])
        await check("a long suggestion in the source wraps on its line's baseline and pushes the text after it down") {
            await self.until {
                guard let suggestion = textView.suggestions.first, let box = textView.box(for: suggestion),
                    let layout = textView.layoutManager
                else { return false }
                let at = layout.glyphIndexForCharacter(at: max(0, suggestion.at - 1))
                let line = layout.lineFragmentRect(forGlyphAt: at, effectiveRange: nil).offsetBy(
                    dx: 0,
                    dy: textView.textContainerOrigin.y
                )
                let next = NSMaxRange(
                    layout.glyphRange(
                        forCharacterRange: (textView.string as NSString).lineRange(
                            for: NSRange(location: suggestion.at, length: 0)
                        ),
                        actualCharacterRange: nil
                    )
                )
                let below =
                    next < layout.numberOfGlyphs
                    ? layout.lineFragmentRect(forGlyphAt: next, effectiveRange: nil).minY
                        + textView.textContainerOrigin.y
                    : .greatestFiniteMagnitude
                return abs(box.minY - line.minY) < 0.5 && box.height > 2 * 22 && box.maxX <= textView.bounds.maxX + 2
                    && below >= box.maxY
            }
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            await snapshot("\(base)-source-wrap.png")
        }
        replaceFile(saved)

        replaceSidecar([])
        send("toggleSource:")
        _ = await until { !self.controller.sourceOn }
    }

    /// ⌘B and ⌘I in the source: wrap the selection in the marks, unwrap it when it is wrapped, and with
    /// nothing selected put a pair down with the caret between. Leaves the text as it found it.
    func sourceFormattingChecks() async {
        let textView = sourceView.textView
        controller.window?.makeFirstResponder(textView)
        let original = textView.string
        let word = (original as NSString).range(of: "Self-test")
        textView.setSelectedRange(word)
        let bold = keyEvent("b", .command, code: 11)
        await check("⌘B wraps the selection in bold marks, keeping it selected") {
            let handled = textView.performKeyEquivalent(with: bold)
            return handled && textView.string.contains("**Self-test**")
                && textView.selectedRange() == NSRange(location: word.location + 2, length: word.length)
        }
        await check("⌘B again unwraps it") {
            let handled = textView.performKeyEquivalent(with: bold)
            return handled && textView.string == original && textView.selectedRange() == word
        }
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let italic = keyEvent("i", .command, code: 34)
        await check("⌘I with nothing selected puts a pair of marks down with the caret between") {
            let handled = textView.performKeyEquivalent(with: italic)
            return handled && textView.string.hasPrefix("**")
                && textView.selectedRange() == NSRange(location: 1, length: 0)
        }
        textView.insertText("", replacementRange: NSRange(location: 0, length: 2))
        await check("the text is as it was after the formatting checks") { textView.string == original }
    }
}
