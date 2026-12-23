import AppKit
import Compression
import FolioKit

/// The colours of the parts of code, in the theme (design/tokens.json), for the light and the dark look.
enum SyntaxColors {
    private static let keyword = AppConfig.color(\.syntaxKeyword)
    private static let string = AppConfig.color(\.syntaxString)
    private static let number = AppConfig.color(\.syntaxNumber)
    private static let comment = AppConfig.color(\.syntaxComment)
    private static let title = AppConfig.color(\.syntaxTitle)
    private static let name = AppConfig.color(\.syntaxName)

    /// The colour of a highlight.js scope, or nil for one that keeps the text colour.
    static func color(for scope: String) -> NSColor? {
        switch scope {
        case "keyword", "selector-tag", "doctag", "deletion": return keyword
        case "string", "regexp", "addition", "template-variable", "selector-attr": return string
        case "number", "literal", "symbol", "meta", "attr", "attribute", "variable", "property", "selector-id",
            "selector-class", "bullet":
            return number
        case "comment", "quote": return comment
        case "title", "built_in", "type", "class", "function", "section": return title
        case "tag", "name": return name
        default: return nil
        }
    }
}

/// Loading the pictures: from the file or the network, a PlantUML command or server, or the hidden
/// diagram page, which belong to the app.
extension PreviewAsset {
    /// The picture, or nil when it cannot be had (a missing file, no network).
    @MainActor
    func load(dark: Bool) async -> NSImage? {
        switch kind {
        case .image(let url):
            return await Self.fetch(url)
        case .plantuml(let code):
            switch AppConfig.plantuml.renderer {
            case .command(let command): return await Self.run(command, input: code).flatMap(NSImage.init(data:))
            case .server(let server):
                guard let url = URL(string: "\(server)/png/\(PlantUML.encode(code))") else { return nil }
                return await Self.fetch(url)
            case nil: return nil
            }
        case .mermaid(let code):
            return await DiagramPage.shared.render(code, dark: dark, theme: AppConfig.theme.id)
        }
    }

    /// What stands in for a diagram that cannot be drawn (no network, a mistake in it): its code.
    func placeholder() -> NSImage? {
        let code: String
        switch kind {
        case .image: return nil
        case .plantuml(let text), .mermaid(let text): code = text
        }
        let text = NSAttributedString(
            string: code,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        let size = NSSize(width: ceil(text.size().width) + 24, height: ceil(text.size().height) + 24)
        return NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            text.draw(at: NSPoint(x: 12, y: 12))
            return true
        }
    }

    /// Runs `command -pipe -tpng` with the diagram on stdin and returns the PNG it writes. An app started
    /// from the Finder has a short PATH, so Homebrew's folders are added for the command (and the
    /// Graphviz it calls). A command that hangs is stopped after 30 seconds.
    private static func run(_ command: [String], input: String) async -> Data? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = command + ["-pipe", "-tpng"]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = PlantUMLSettings.searchPath(environment["PATH"]).joined(separator: ":")
            process.environment = environment
            let stdin = Pipe()
            let stdout = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        }.value
    }

    @MainActor
    private static func fetch(_ url: URL) async -> NSImage? {
        if url.isFileURL { return NSImage(contentsOf: url) }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return NSImage(data: data)
    }
}

/// The encoding of a diagram into a PlantUML server's URL: raw deflate, then its own base64.
enum PlantUML {
    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")

    static func encode(_ text: String) -> String {
        let input = Array(text.utf8)
        let capacity = input.count + 1024
        var output = [UInt8](repeating: 0, count: capacity)
        let size = compression_encode_buffer(&output, capacity, input, input.count, nil, COMPRESSION_ZLIB)
        let bytes = Array(output.prefix(size))
        var result = ""
        var index = 0
        while index < bytes.count {
            let b1 = bytes[index]
            let b2: UInt8 = index + 1 < bytes.count ? bytes[index + 1] : 0
            let b3: UInt8 = index + 2 < bytes.count ? bytes[index + 2] : 0
            for six in [b1 >> 2, ((b1 & 0x3) << 4) | (b2 >> 4), ((b2 & 0xF) << 2) | (b3 >> 6), b3 & 0x3F] {
                result.append(alphabet[Int(six)])
            }
            index += 3
        }
        return result
    }
}
