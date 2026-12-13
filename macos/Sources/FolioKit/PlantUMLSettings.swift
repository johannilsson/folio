import Foundation

/// How `plantuml` blocks are drawn: off (they stay code), by a command on this Mac, or by a server.
/// Nothing is bundled. Settings ▸ Diagrams sets it; the values are kept in the app's defaults.
public struct PlantUMLSettings: Equatable {
    public enum Mode: String, CaseIterable {
        case off, command, server
    }

    /// What draws a diagram: a command's words (run as `<words> -pipe -tpng`) or a server's address.
    public enum Renderer: Equatable {
        case command([String])
        case server(String)
    }

    /// The program a command without one runs: Homebrew's `plantuml`.
    public static let defaultCommand = "plantuml"

    public var mode: Mode
    public var command: String
    public var server: String

    public init(mode: Mode, command: String = "", server: String = "") {
        self.mode = mode
        self.command = command
        self.server = server
    }

    /// Read from the defaults. Without a mode (set before there was a Settings window, by `defaults write`),
    /// a command wins over a server, and neither set is off.
    public init(mode: String?, command: String?, server: String?) {
        self.command = command ?? ""
        self.server = server ?? ""
        if let mode, let known = Mode(rawValue: mode) {
            self.mode = known
        } else if !Self.words(of: self.command).isEmpty {
            self.mode = .command
        } else if Self.address(self.server) != nil {
            self.mode = .server
        } else {
            self.mode = .off
        }
    }

    /// What draws the diagrams, or nil when a block stays code. An empty command is `plantuml`; an
    /// empty server is none.
    public var renderer: Renderer? {
        switch mode {
        case .off: return nil
        case .command:
            let words = Self.words(of: command)
            return .command(words.isEmpty ? [Self.defaultCommand] : words)
        case .server: return Self.address(server).map(Renderer.server)
        }
    }

    /// The folders a command is looked for in: Homebrew's, then the app's PATH. An app started from the
    /// Finder has a short PATH.
    public static func searchPath(_ path: String?) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin"] + (path ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
    }

    /// Where a program is: itself when it is a path, else the first folder that has it; nil when it is
    /// nowhere.
    public static func locate(_ program: String, in folders: [String], isExecutable: (String) -> Bool) -> String? {
        if program.contains("/") {
            let path = (program as NSString).expandingTildeInPath
            return isExecutable(path) ? path : nil
        }
        return folders.map { ($0 as NSString).appendingPathComponent(program) }.first(where: isExecutable)
    }

    /// The line under the settings: what the choice does, or what is missing for it to work.
    public func hint(path: String?, isExecutable: (String) -> Bool) -> String {
        switch renderer {
        case nil where mode == .server:
            return "Enter the address of a PlantUML server, such as https://plantuml.example.com/plantuml."
        case nil:
            return "PlantUML blocks show as code."
        case .command(let words)?:
            guard let found = Self.locate(words[0], in: Self.searchPath(path), isExecutable: isExecutable) else {
                return "\(words[0]) was not found. Install it with “brew install plantuml”, or enter the path to it."
            }
            return "Diagrams are drawn on this Mac by \(found)."
        case .server(let url)?:
            guard let host = URL(string: url)?.host, url.hasPrefix("https://") || url.hasPrefix("http://") else {
                return "The address starts with https:// or http://."
            }
            return "The text of each diagram is sent to \(host)."
        }
    }

    private static func words(of command: String) -> [String] {
        command.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The server's address without spaces or a trailing slash, or nil when there is none.
    private static func address(_ server: String) -> String? {
        let url = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        return url.hasSuffix("/") ? String(url.dropLast()) : url
    }
}
