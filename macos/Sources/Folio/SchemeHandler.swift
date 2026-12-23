import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves the built frontend (`frontend/dist`: the diagram page) under `folio://app/`.
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "folio"

    private let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var path = url.path
        if path.isEmpty || path == "/" { path = "/diagram.html" }
        let file = root.appendingPathComponent(path).standardizedFileURL

        // Never serve anything outside the bundle directory.
        guard file.path.hasPrefix(root.path + "/"),
            let data = try? Data(contentsOf: file)
        else {
            respond(task, url: url, status: 404, mime: "text/plain", data: Data("not found".utf8))
            return
        }
        respond(task, url: url, status: 200, mime: Self.mimeType(for: file), data: data)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func respond(_ task: any WKURLSchemeTask, url: URL, status: Int, mime: String, data: Data) {
        guard
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": mime, "Content-Length": String(data.count)]
            )
        else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    // Module scripts are refused unless served as a JavaScript type, and the system
    // table has been inconsistent about `.js`, so pin the web types.
    private static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "html": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json"
        case "svg": return "image/svg+xml"
        case "wasm": return "application/wasm"
        default:
            return UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
