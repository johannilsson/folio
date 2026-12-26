import AppKit
import FolioKit

/// A set of files in its own window.
extension SelfTest {
    // MARK: sets

    /// A set of two files in separate "repos", opened in its own window: the sidebar, switching
    /// files in place, badges, and the manifest kept in step with `folio set` from a terminal.
    func setScenario() async {
        // A throwaway config folder, so the real sets are never touched. The CLI inherits it.
        let config = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-selftest-config-\(UUID().uuidString)").resolvingSymlinksInPath()
        dirs.append(config)
        setenv("FOLIO_CONFIG_DIR", config.path, 1)
        defer { unsetenv("FOLIO_CONFIG_DIR") }

        guard let alpha = try? tempCopy(named: "alpha.md"), let beta = try? tempCopy(named: "beta.md"),
            let gamma = try? tempCopy(named: "gamma.md")
        else {
            report("set files are created", false)
            return
        }
        // The marker leads, since the source editor only renders what is near the top; the long
        // tail gives the scroll-position check something to scroll.
        let tail = (1...150).map { "Paragraph \($0) of the long file.\n\n" }.joined()
        try? ("BETA MARKER\n\n" + String(contentsOf: beta, encoding: .utf8) + "\n" + tail).write(
            to: beta,
            atomically: false,
            encoding: .utf8
        )
        do { try Rust.setAdd("demo", files: [alpha, beta]) } catch {
            report("the set is created: \(error)", false)
            return
        }
        guard let win = app.openSet("demo") else {
            report("the set opens", false)
            return
        }
        let alphaID = win.sidebar.fileIDs[0]
        let betaID = win.sidebar.fileIDs[1]
        let betaDir = beta.deletingLastPathComponent()
        // The window's subtitle is the name of the file it shows.
        func filename() -> String? { win.window?.subtitle }
        let sv = win.scrollHost.source

        await check("the set opens in a window titled by the set, with its files in a sidebar") {
            win.window?.title == "demo" && win.sidebar.fileIDs.count == 2 && win.sidebar.selectedID == alphaID
        }
        await check("files are grouped under their repo folders") { win.sidebar.headerTitles.count == 2 }
        // Dropping the second repo's heading above the first moves its files up, in the manifest too.
        win.sidebar.moveGroup(win.sidebar.headerTitles[1], toRow: 0)
        await check("dragging a repo heading reorders the groups and the set's manifest") {
            await self.until {
                win.sidebar.fileIDs == [betaID, alphaID] && (try? Rust.setLoad("demo"))?.files.first?.id == betaID
            }
        }
        win.sidebar.moveGroup(win.sidebar.headerTitles[0], toRow: Int.max)
        await check("dropping a heading at the end of the list moves its group last") {
            await self.until { win.sidebar.fileIDs == [alphaID, betaID] }
        }
        await check("the sidebar and the editor run to the top of the window, the text starting below the toolbar") {
            guard let window = win.window, let frame = window.contentView?.superview else { return false }
            let sidebarTop = win.sidebar.view.convert(win.sidebar.view.bounds, to: nil).maxY
            let editorTop = win.scrollHost.convert(win.scrollHost.bounds, to: nil).maxY
            let windowTop = frame.bounds.maxY
            let titlebarOnTop =
                frame.subviews.last.map { String(describing: type(of: $0)) == "NSTitlebarContainerView" } ?? false
            // The sidebar panel is inset a few points; the editor runs up there too, its text inset by the toolbar.
            return windowTop - sidebarTop < 16 && windowTop - editorTop < 16 && win.scrollHost.contentInsets.top > 30
                && titlebarOnTop
        }
        await check("the selected file has the soft grey selection, as in Finder") {
            await self.until { win.sidebar.selectedRowIsSoft }
        }
        await check("the window opens on the first file, in the preview") {
            await self.until {
                filename() == "alpha.md" && win.scrollHost.preview.textView.string.contains("The last paragraph.")
            }
        }
        // The typing checks below use the source editor.
        win.toggleSource(nil)
        await check("the source editor shows for the set, on the first file") {
            await self.until { win.sourceOn && !sv.isHidden && sv.textView.string.contains("The last paragraph.") }
        }

        // Picking a file in the sidebar swaps the document in place.
        win.sidebar.choose(betaID)
        await check("choosing a file in the sidebar shows it in place") {
            await self.until { filename() == "beta.md" }
        }
        await check("it is the other file's content") {
            await self.until { sv.textView.string.contains("BETA MARKER") }
        }
        await check("the window subtitle follows") { win.window?.subtitle == "beta.md" && win.currentID == betaID }

        // Edits go to the file on screen, not the first one.
        win.window?.makeFirstResponder(sv.textView)
        sv.textView.insertText("QQ", replacementRange: NSRange(location: 0, length: 0))
        await check("typing is saved to the file shown") {
            await self.until { (try? String(contentsOf: beta, encoding: .utf8))?.contains("QQ") == true }
        }
        await check("and not to the other file") {
            !((try? String(contentsOf: alpha, encoding: .utf8))?.contains("QQ") ?? true)
        }

        // Scroll position comes back when a file is shown again, and a new file starts at the top.
        // The window's scroll view scrolls the text, which is as tall as it is.
        let host = win.scrollHost
        var scrolled = 0.0
        await check("the source is as tall as its text, and the long file scrolled") {
            await self.until(seconds: 15) {
                guard host.contentHeight > 1600, abs(sv.frame.height - host.contentHeight) < 2 else { return false }
                host.contentView.scroll(to: NSPoint(x: 0, y: 1500))
                host.reflectScrolledClipView(host.contentView)
                scrolled = host.scrollOffset
                return scrolled > 1000
            }
        }
        win.sidebar.choose(alphaID)
        _ = await until { filename() == "alpha.md" }
        await check("another file starts at the top") {
            await self.until { host.scrollOffset == 0 }
        }
        win.sidebar.choose(betaID)
        _ = await until { filename() == "beta.md" }
        await check("coming back restores the scroll position") {
            await self.until { abs(host.scrollOffset - scrolled) < 80 }
        }
        host.contentView.scroll(to: .zero)
        host.reflectScrolledClipView(host.contentView)

        await scrollingChecks(win)

        // An edit made just before switching is saved, and undo in the next file stays in that file.
        win.window?.makeFirstResponder(sv.textView)
        sv.textView.insertText("UNSAVED-MARKER", replacementRange: NSRange(location: 0, length: 0))
        win.sidebar.choose(alphaID)
        await check("an edit made just before switching is saved") {
            await self.until { (try? String(contentsOf: beta, encoding: .utf8))?.contains("UNSAVED-MARKER") == true }
        }
        _ = await until { filename() == "alpha.md" && !sv.textView.string.contains("BETA MARKER") }
        let alphaBefore = (try? String(contentsOf: alpha, encoding: .utf8)) ?? ""
        win.window?.makeFirstResponder(sv.textView)
        sv.undo()
        try? await Task.sleep(nanoseconds: 700_000_000)
        await check("undo in the new file never reaches back into the previous one") {
            !sv.textView.string.contains("UNSAVED-MARKER")
                && (try? String(contentsOf: beta, encoding: .utf8))?.contains("UNSAVED-MARKER") == true
                && (try? String(contentsOf: alpha, encoding: .utf8)) == alphaBefore
        }
        win.sidebar.choose(betaID)
        _ = await until { filename() == "beta.md" }

        await unsavedTypingChecks(win, shown: beta, shownID: betaID, otherID: alphaID)

        // An agent annotates the second file; its badge appears.
        let annotate = cli(
            [
                "annotate", "beta.md", "--kind", "comment", "--context-before", "Natural wine is made with ",
                "--target", "minimal intervention", "--comment", "check", "--author", "agent", "--source", "agent",
            ],
            in: betaDir
        )
        await check("folio annotate on a set file succeeds") { annotate.status == 0 }
        await check("the sidebar badge counts it") { await self.until { win.sidebar.badge(for: betaID) == 1 } }
        await check("the other file has no badge") { win.sidebar.badge(for: alphaID) == 0 }
        // Annotations stay with their file: the cards of the previous file do not linger after a swap.
        await check("the annotation's card shows on its own file") {
            await self.until { win.annotations.cards.count == 1 }
        }
        win.sidebar.choose(alphaID)
        await check("the other file shows no cards") {
            let swapped = await self.until { filename() == "alpha.md" }
            let cleared = await self.until { win.annotations.cards.isEmpty }
            return swapped && cleared
        }
        win.sidebar.choose(betaID)
        await check("the cards come back with the file") {
            let swapped = await self.until { filename() == "beta.md" }
            let back = await self.until { win.annotations.cards.count == 1 }
            return swapped && back
        }
        await check("back on its file, the card is anchored beside its text and the text is marked in the source") {
            await self.until {
                guard let card = win.annotations.cards.values.first, win.annotations.anchors[card.annotation.id] != nil
                else {
                    return false
                }
                let range = (sv.textView.string as NSString).range(of: "minimal intervention")
                guard range.location != NSNotFound else { return false }
                let mark = sv.textView.layoutManager?.temporaryAttribute(
                    .backgroundColor,
                    atCharacterIndex: range.location,
                    effectiveRange: nil
                )
                return !card.isUnanchored && mark != nil
            }
        }
        // The comments pane of a set window, in the source view: the card is on screen, not just in the model.
        win.toggleComments(nil)
        await check("the card is visible in the comments pane of a set window") {
            await self.until { self.visibleCards(in: win).count == 1 }
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await snapshot("\(base)-source-pane.png", of: win)
        }
        // The same in the preview: each file brings its own cards.
        win.toggleSource(nil)
        _ = await until { !win.sourceOn }
        await check("a set window's preview shows the open file's annotations in the pane") {
            await self.until(seconds: 8) { self.visibleCards(in: win).count == 1 }
        }
        win.sidebar.choose(alphaID)
        await check("the other file's preview has no cards, and the first file's do not linger") {
            let swapped = await self.until { filename() == "alpha.md" }
            let cleared = await self.until { win.annotations.cards.isEmpty }
            return swapped && cleared
        }
        win.sidebar.choose(betaID)
        await check("the cards come back with the file in the preview") {
            await self.until(seconds: 8) { self.visibleCards(in: win).count == 1 }
        }
        // The preview scrolls with the wheel, Find, typing and dragging as the source does.
        _ = await until { filename() == "beta.md" }
        await scrollingChecks(win)
        win.toggleSource(nil)
        _ = await until { win.sourceOn }
        win.toggleComments(nil)
        // Refreshing the badges must not move the window or the selection off the open file.
        try? await Task.sleep(nanoseconds: 700_000_000)
        await check("a sidebar refresh keeps the open file open") {
            win.currentID == betaID && win.sidebar.selectedID == betaID && win.window?.subtitle == "beta.md"
        }
        if let base = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT"] {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await snapshot("\(base)-set.png", of: win)
        }

        // `folio set add` from a terminal changes the manifest; the sidebar follows.
        let added = cli(["set", "add", "demo", gamma.path])
        await check("folio set add succeeds") { added.status == 0 }
        await check("the sidebar picks up the new file") {
            await self.until(seconds: 6) { win.sidebar.fileIDs.count == 3 }
        }

        // Removing a file from the set leaves it on disk.
        let gammaID = win.sidebar.fileIDs.first { $0 != alphaID && $0 != betaID } ?? ""
        await withCheckedContinuation { continuation in win.remove(gammaID) { continuation.resume() } }
        await check("removing a file updates the manifest the CLI reads") {
            await self.until { self.cli(["set", "list", "demo"]).output.split(separator: "\n").count == 2 }
        }
        await check("the file itself stays") { FileManager.default.fileExists(atPath: gamma.path) }
        await check("the sidebar drops it") { win.sidebar.fileIDs.count == 2 }

        // Removing the file on screen moves the window to another file first, saving it.
        await withCheckedContinuation { continuation in win.remove(betaID) { continuation.resume() } }
        await check("removing the open file switches to another") {
            await self.until { filename() == "alpha.md" && win.currentID == alphaID }
        }
        await check("the removed file kept its edit") {
            (try? String(contentsOf: beta, encoding: .utf8))?.contains("QQ") == true
        }
        await withCheckedContinuation { continuation in win.remove(alphaID) { continuation.resume() } }
        await check("the last file cannot be removed") { win.sidebar.fileIDs == [alphaID] }

        await check("opening the set again brings the same window forward") { self.app.openSet("demo") === win }

        win.performDeleteSet()
        await check("deleting the set removes its manifest and closes the window") {
            (try? Rust.setLoad("demo")) == nil && self.app.openSetCount == 0
        }
        await check("deleting the set leaves the files") { FileManager.default.fileExists(atPath: alpha.path) }
    }

    /// Typing that cannot be saved keeps the window on its file, whichever way another one is asked for. The source
    /// shows `shown`, and does so again at the end.
    private func unsavedTypingChecks(_ win: SetWindowController, shown: URL, shownID: String, otherID: String) async {
        let source = win.scrollHost.source
        let history = win.history
        func disk() -> String { (try? String(contentsOf: shown, encoding: .utf8)) ?? "" }
        func stays(with typing: String) -> Bool {
            win.currentID == shownID && win.window?.subtitle == shown.lastPathComponent
                && win.sidebar.selectedID == shownID && source.textView.string.hasPrefix(typing)
                && win.window?.attachedSheet != nil && win.history == history
        }

        // Another program changes the file before the typing is saved.
        win.window?.makeFirstResponder(source.textView)
        source.textView.insertText("KEPT-TYPING", replacementRange: NSRange(location: 0, length: 0))
        try? (disk() + "\nChanged by another program.\n").write(to: shown, atomically: false, encoding: .utf8)
        win.sidebar.choose(otherID)
        await check("picking another file stays on the one whose typing conflicts with a change on disk, and asks") {
            stays(with: "KEPT-TYPING")
        }
        win.goBack(nil)
        await check("Back stays on the file too, and so does the history") { stays(with: "KEPT-TYPING") }
        pressSheetButton("Keep Mine", in: win)
        await check("Keep Mine writes the typing to its file") {
            await self.until { disk().hasPrefix("KEPT-TYPING") && win.window?.attachedSheet == nil }
        }

        // The file cannot be written.
        try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: shown.path)
        source.textView.insertText("UNWRITTEN", replacementRange: NSRange(location: 0, length: 0))
        var wentOn = false
        win.sidebar.choose(otherID)
        win.openFile(otherID) { wentOn = true }
        await check("picking another file stays on the one whose save fails, and shows the error") {
            stays(with: "UNWRITTEN") && !wentOn && !disk().contains("UNWRITTEN")
        }
        if let sheet = win.window?.attachedSheet { win.window?.endSheet(sheet) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: shown.path)
        win.sidebar.choose(otherID)
        await check("once it can be saved, the other file is shown and the typing is on disk") {
            await self.until { win.currentID == otherID && win.sidebar.selectedID == otherID }
                && disk().hasPrefix("UNWRITTEN") && !source.textView.string.contains("UNWRITTEN")
        }
        win.sidebar.choose(shownID)
        _ = await until { win.currentID == shownID }
    }

    /// Which changes are open is kept by number, so another file of the set must not open its own changes of the same
    /// numbers: two files with two changes each, in a git repository. Skipped with a note where there is no git.
    func setChangeChecks() async {
        guard let git = GitBinary.find(exists: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            print("SKIP  the changes of a set's files: no git (Homebrew's or Apple's developer tools)")
            return
        }
        let config = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-selftest-config-\(UUID().uuidString)").resolvingSymlinksInPath()
        dirs.append(config)
        setenv("FOLIO_CONFIG_DIR", config.path, 1)
        defer { unsetenv("FOLIO_CONFIG_DIR") }

        let committed = "Before.\n\nKept.\n\nEarlier.\n"
        let changed = "Now.\n\nKept.\n\nLater.\n"
        let names = ["one.md", "two.md"]
        guard
            let folder = committedFolder(
                Dictionary(uniqueKeysWithValues: names.map { ($0, "# \($0)\n\n" + committed) }),
                git: git
            )
        else {
            report("the set's files are committed", false)
            return
        }
        let files = names.map { folder.appendingPathComponent($0) }
        do {
            for file in files {
                try "# \(file.lastPathComponent)\n\n\(changed)".write(to: file, atomically: true, encoding: .utf8)
            }
            try Rust.setAdd("changes", files: files)
        } catch {
            report("the set of changed files is created: \(error)", false)
            return
        }
        guard let win = app.openSet("changes"), win.sidebar.fileIDs.count == 2 else {
            report("the set of changed files opens", false)
            return
        }
        let preview = win.scrollHost.preview
        let source = win.scrollHost.source
        let oneID = win.sidebar.fileIDs[0]
        let twoID = win.sidebar.fileIDs[1]

        await check("Show All Changes opens both changes of a set's file") {
            let marked = await self.until { preview.runs.runs.count == 2 }
            win.toggleAllChanges(nil)
            return marked && preview.openChanges.count == 2 && preview.textView.string.contains("Before")
        }
        win.sidebar.choose(twoID)
        await check("the next file of the set starts with its changes closed in the preview") {
            let marked = await self.until {
                preview.textView.string.contains("two.md") && preview.runs.runs.count == 2
            }
            return marked && preview.openChanges.isEmpty && !preview.textView.string.contains("Before")
                && !preview.textView.string.contains("Earlier")
        }
        win.setMode(.source)
        await check("Show All Changes opens both changes in the source") {
            let marked = await self.until { win.sourceOn && source.runs.runs.count == 2 }
            win.toggleAllChanges(nil)
            return marked && source.openChanges.count == 2 && source.textView.removedBlocks.count == 2
        }
        win.sidebar.choose(oneID)
        await check("the next file of the set starts with its changes closed in the source") {
            let marked = await self.until {
                source.textView.string.contains("one.md") && source.runs.runs.count == 2
            }
            return marked && source.openChanges.isEmpty && source.textView.removedBlocks.isEmpty
                && source.textView.removedWords.isEmpty
        }
        win.window?.close()
    }
}
