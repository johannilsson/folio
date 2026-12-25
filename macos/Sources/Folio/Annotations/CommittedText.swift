import FolioKit
import Foundation

/// The committed text of the file a window shows, read again only when HEAD has moved since it was read (a commit, a
/// checkout): what the change marks of the source and the preview compare with.
@MainActor
final class CommittedCopy {
    /// The file as committed, nil outside git or before it is read.
    private(set) var text: String?
    private var head: String?
    private var file: URL?
    private var task: Task<Void, Never>?
    /// The text was read again.
    var onChange: () -> Void = {}

    /// Reads `file` as committed if it is another file, or HEAD has moved.
    func refresh(_ file: URL) {
        if file != self.file {
            // The marks of the last file do not belong to this one.
            self.file = file
            head = nil
            text = nil
            onChange()
        }
        task?.cancel()
        task = Task { [weak self] in
            let head = await CommittedText.head(of: file)
            guard let self, !Task.isCancelled, self.file == file else { return }
            guard head == nil || head != self.head else { return }
            let text = head == nil ? nil : await CommittedText.text(of: file)
            guard !Task.isCancelled, self.file == file else { return }
            self.head = head
            self.text = text
            onChange()
        }
    }
}

/// A file as git last committed it, for the change marks beside the source (`LineChanges`). Asked of
/// git itself, off the main thread; a git that does not answer within a few seconds is stopped. Nil for a
/// file outside a repository, one not committed yet, and when there is no git (`GitBinary`).
enum CommittedText {
    private static let git: String? = GitBinary.find { FileManager.default.isExecutableFile(atPath: $0) }

    /// Whether there is a git to ask, for the self-test.
    static var available: Bool { git != nil }

    /// The commit HEAD is at in `file`'s repository: when it moves (a commit, a checkout), the committed
    /// text is read again.
    static func head(of file: URL) async -> String? {
        guard let output = await run(["rev-parse", "HEAD"], in: file.deletingLastPathComponent()) else { return nil }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `file` as it is in HEAD.
    static func text(of file: URL) async -> String? {
        guard
            let output = await run(["show", "HEAD:./" + file.lastPathComponent], in: file.deletingLastPathComponent())
        else { return nil }
        return String(data: output, encoding: .utf8)
    }

    /// What `git -C folder arguments` writes, or nil when it fails.
    private static func run(_ arguments: [String], in folder: URL) async -> Data? {
        guard let git else { return nil }
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: git)
            process.arguments = ["-C", folder.path] + arguments
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        }.value
    }
}
