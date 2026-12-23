import CoreServices
import FolioKit
import Foundation

/// Says what changed under some folders, down to single files (FSEvents), in batches on the main queue: each
/// folder's changes, at paths under the folder as it was given (`FolderWatch.local`). It follows paths, not
/// files, so a file saved by writing a new one in its place is still seen; the watchers `Document` does not use
/// follow the file (see decisions).
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    /// Each folder as given, and its real path, which is what FSEvents reports.
    private let folders: [(folder: String, real: String)]
    private let onEvents: (_ folder: String, _ events: [FolderWatch.Event]) -> Void

    init(folders: [String], onEvents: @escaping (_ folder: String, _ events: [FolderWatch.Event]) -> Void) {
        self.folders = folders.map { ($0, Self.realPath($0)) }
        self.onEvents = onEvents
        start()
    }

    deinit { stop() }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func start() {
        guard !folders.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.received(list, Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        // Down to files, and told when a watched folder itself moves.
        let options =
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
        guard
            let created = FSEventStreamCreate(
                nil,
                callback,
                &context,
                folders.map(\.real) as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.2,
                FSEventStreamCreateFlags(options)
            )
        else { return }
        stream = created
        FSEventStreamSetDispatchQueue(created, .main)
        FSEventStreamStart(created)
    }

    private func received(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        var batches: [String: [FolderWatch.Event]] = [:]
        for (path, flag) in zip(paths, flags) {
            func has(_ bit: Int) -> Bool { flag & FSEventStreamEventFlags(bit) != 0 }
            let lost =
                has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagUserDropped)
                || has(kFSEventStreamEventFlagKernelDropped) || has(kFSEventStreamEventFlagRootChanged)
            let event = { (local: String) in
                FolderWatch.Event(
                    path: local,
                    isFolder: has(kFSEventStreamEventFlagItemIsDir),
                    moved: has(kFSEventStreamEventFlagItemCreated) || has(kFSEventStreamEventFlagItemRemoved)
                        || has(kFSEventStreamEventFlagItemRenamed),
                    lost: lost
                )
            }
            // Each folder it is in: one folder of the set can be inside another, and then both list its files.
            let owners = folders.compactMap { pair in
                FolderWatch.local(path, realFolder: pair.real, folder: pair.folder).map { (pair.folder, $0) }
            }
            for (folder, local) in owners { batches[folder, default: []].append(event(local)) }
            if owners.isEmpty, lost {
                // Lost track somewhere above them (the system dropped events, a folder moved): every folder.
                for pair in folders {
                    batches[pair.folder, default: []].append(FolderWatch.Event(path: pair.folder, lost: true))
                }
            }
        }
        for (folder, events) in batches { onEvents(folder, events) }
    }

    private static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
