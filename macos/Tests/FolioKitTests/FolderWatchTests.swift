import FolioKit
import Testing

@Suite struct FolderWatchTests {
    let folder = "/w/wiki"
    let files: Set<String> = ["/w/wiki/a.md", "/w/wiki/area/b.md", "/w/wiki/area/c.md"]

    func apply(_ events: [FolderWatch.Event], onDisk: Set<String> = []) -> (files: Set<String>, rescan: Set<String>) {
        FolderWatch.apply(events, to: files, folder: folder, isFile: { onDisk.contains($0) })
    }

    @Test func aMarkdownFileIsThereWhenItIsOnDisk() {
        let added = apply([.init(path: "/w/wiki/new.md", moved: true)], onDisk: ["/w/wiki/new.md"])
        #expect(added.files == files.union(["/w/wiki/new.md"]))
        #expect(added.rescan.isEmpty)
        // Removed, or renamed away: not on disk any more.
        #expect(apply([.init(path: "/w/wiki/a.md", moved: true)]).files == files.subtracting(["/w/wiki/a.md"]))
    }

    @Test func aRenameIsTheOldNameGoneAndTheNewOneThere() {
        let renamed = apply(
            [.init(path: "/w/wiki/a.md", moved: true), .init(path: "/w/wiki/z.md", moved: true)],
            onDisk: ["/w/wiki/z.md"]
        )
        #expect(renamed.files == ["/w/wiki/z.md", "/w/wiki/area/b.md", "/w/wiki/area/c.md"])
    }

    @Test func whatABuildWritesChangesNothing() {
        let events: [FolderWatch.Event] = [
            .init(path: "/w/wiki/app/build/out.class", moved: true), .init(path: "/w/wiki/notes.txt", moved: true),
            .init(path: "/w/wiki/.git/index"), .init(path: "/w/wiki/node_modules/pkg/readme.md", moved: true),
            .init(path: "/w/wiki/.obsidian/w.md", moved: true), .init(path: "/elsewhere/x.md", moved: true),
        ]
        let after = apply(
            events,
            onDisk: ["/w/wiki/node_modules/pkg/readme.md", "/w/wiki/.obsidian/w.md", "/elsewhere/x.md"]
        )
        #expect(after.files == files)
        #expect(after.rescan.isEmpty)
    }

    @Test func aFolderThatCameWentOrMovedIsWalkedAgain() {
        let after = apply([
            .init(path: "/w/wiki/imported", isFolder: true, moved: true), .init(path: "/w/wiki/area", isFolder: true),
        ])
        // Only one whose place changed: a folder whose contents changed tells nothing new.
        #expect(after.rescan == ["/w/wiki/imported"])
        #expect(after.files == files)
    }

    @Test func lostEventsWalkAgainWhatTheyWereAbout() {
        #expect(apply([.init(path: "/w/wiki/area", isFolder: true, lost: true)]).rescan == ["/w/wiki/area"])
        // The folder itself moved, or the file system lost track above it: all of it.
        #expect(apply([.init(path: "/w", lost: true)]).rescan == [folder])
    }

    @Test func aFolderWalkedAgainCoversTheFoldersInIt() {
        let events: [FolderWatch.Event] = [
            .init(path: "/w/wiki/area/deep", isFolder: true, moved: true),
            .init(path: "/w/wiki/area", isFolder: true, lost: true),
            .init(path: "/w/wiki/areas", isFolder: true, moved: true),
        ]
        #expect(apply(events).rescan == ["/w/wiki/area", "/w/wiki/areas"])
    }

    @Test func aWalkReplacesWhatWasKnownUnderTheFolder() {
        let after = FolderWatch.replacing(
            "/w/wiki/area",
            with: ["/w/wiki/area/d.md"],
            in: files.union(["/w/wiki/areas/e.md"])
        )
        #expect(after == ["/w/wiki/a.md", "/w/wiki/area/d.md", "/w/wiki/areas/e.md"])
    }

    @Test func aRealPathIsTurnedIntoTheFoldersPath() {
        // FSEvents reports /private/tmp/… for a folder the set names /tmp/….
        #expect(
            FolderWatch.local("/private/tmp/wiki/a.md", realFolder: "/private/tmp/wiki", folder: "/tmp/wiki")
                == "/tmp/wiki/a.md"
        )
        #expect(
            FolderWatch.local("/private/tmp/wiki", realFolder: "/private/tmp/wiki", folder: "/tmp/wiki") == "/tmp/wiki"
        )
        #expect(
            FolderWatch.local("/private/tmp/wikis/a.md", realFolder: "/private/tmp/wiki", folder: "/tmp/wiki") == nil
        )
    }
}
