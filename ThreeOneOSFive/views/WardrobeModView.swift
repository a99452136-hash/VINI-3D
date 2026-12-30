import SwiftUI
import WebKit
import UIKit
import Network

private enum WardrobeModTarget {
    static let projectID = UUID(uuidString: "A1B2C3D4-1111-4F00-9105-00A10B0D0001")!

    static func target(for version: String) -> (bundleID: String, relativePath: String)? {
        switch version {
        case "ios-normal":
            return (
                "com.dts.freefireth",
                "Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/optionalab_avatar_66.1GZrX1l5Sm~2FgqXYqB7dDyULWdn4~3D"
            )
        case "ios-max":
            return (
                "com.dts.freefiremax",
                "Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/optionalab_avatar_66.PB9xjBkeW6coem1hSCiGvokg7O8~3D"
            )
        default:
            return nil
        }
    }
}

struct WardrobeModView: View {
    @StateObject private var model = WardrobeModWebModel()

    var body: some View {
        CompatNavigationStack {
            WardrobeModWebView(model: model)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle("TEXTURAS")
                .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { model.refreshAppliedState() }
    }
}

/// Servidor HTTP minimo en 127.0.0.1 que sirve los archivos de WardrobeModWeb.
/// Un origen http real evita las restricciones de file:// y de esquemas custom en
/// WKWebView (modulos ES, fetch, workers desde blob, localStorage, WebGL).
private final class WardrobeLocalServer {
    private let root: URL
    private let queue = DispatchQueue(label: "wardrobe.local-server")
    private var listener: NWListener?
    private var reportedStart = false
    private(set) var port: UInt16 = 0

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    func start(completion: @escaping (UInt16?) -> Void) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Solo loopback: el servidor nunca queda expuesto en la red local.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)

        do {
            let listener = try NWListener(using: parameters)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.reportedStart else { return }
                switch state {
                case .ready:
                    guard let rawPort = listener.port?.rawValue else { return }
                    self.reportedStart = true
                    self.port = rawPort
                    completion(rawPort)
                case .failed, .cancelled:
                    self.reportedStart = true
                    completion(nil)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        } catch {
            completion(nil)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }
            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: accumulated[accumulated.startIndex..<headerEnd.lowerBound], as: UTF8.self)
                let firstLine = head.components(separatedBy: "\r\n").first ?? ""
                let parts = firstLine.split(separator: " ").map(String.init)
                let method = parts.first ?? "GET"
                let target = parts.count > 1 ? parts[1] : "/"
                self.respond(connection: connection, method: method, target: target)
                return
            }
            if error != nil || isComplete || accumulated.count > 1_048_576 {
                connection.cancel()
                return
            }
            self.receive(connection, buffer: accumulated)
        }
    }

    private func respond(connection: NWConnection, method: String, target: String) {
        var pathOnly = target
        if let queryIndex = pathOnly.firstIndex(of: "?") {
            pathOnly = String(pathOnly[..<queryIndex])
        }
        if let hashIndex = pathOnly.firstIndex(of: "#") {
            pathOnly = String(pathOnly[..<hashIndex])
        }
        let decoded = pathOnly.removingPercentEncoding ?? pathOnly
        var relative = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        if relative.isEmpty {
            relative = "index.html"
        }

        let fileURL = root.appendingPathComponent(relative).standardizedFileURL
        guard fileURL.path == root.path || fileURL.path.hasPrefix(root.path + "/") else {
            send(
                connection: connection,
                status: "403 Forbidden",
                data: Data("Forbidden".utf8),
                contentType: "text/plain; charset=utf-8",
                includeBody: method != "HEAD"
            )
            return
        }

        guard let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]) else {
            send(
                connection: connection,
                status: "404 Not Found",
                data: Data("Not found".utf8),
                contentType: "text/plain; charset=utf-8",
                includeBody: method != "HEAD"
            )
            return
        }

        send(
            connection: connection,
            status: "200 OK",
            data: data,
            contentType: Self.mimeType(for: fileURL.pathExtension),
            includeBody: method != "HEAD"
        )
    }

    private func send(
        connection: NWConnection,
        status: String,
        data: Data,
        contentType: String,
        includeBody: Bool
    ) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(data.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"

        var payload = Data(head.utf8)
        if includeBody {
            payload.append(data)
        }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "gz": return "application/gzip"
        case "bin": return "application/octet-stream"
        case "wasm": return "application/wasm"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

@MainActor
private final class WardrobeModWebModel: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    private let server: WardrobeLocalServer?
    private var pendingApplyVersion: String?

    override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let controller = WKUserContentController()
        let hasAppliedReceipt = DevicePatchService.latestReceipt(projectID: WardrobeModTarget.projectID) != nil
        let bootScript = """
        window.__WARDROBE_APP_MODE__ = true;
        window.__WARDROBE_INITIAL_APPLIED__ = \(hasAppliedReceipt ? "true" : "false");
        """
        controller.addUserScript(WKUserScript(
            source: bootScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = UIColor.systemBackground
        webView.scrollView.backgroundColor = UIColor.systemBackground
        self.webView = webView

        if let root = Bundle.main.url(forResource: "WardrobeModWeb", withExtension: nil) {
            self.server = WardrobeLocalServer(root: root)
        } else {
            self.server = nil
        }

        super.init()
        controller.add(self, name: "wardrobeMod")
        webView.navigationDelegate = self
        load()
    }

    func load() {
        guard let server else {
            loadFallback()
            return
        }
        server.start { [weak self] port in
            Task { @MainActor in
                guard let self else { return }
                guard let port, let url = URL(string: "http://127.0.0.1:\(port)/index.html") else {
                    self.loadFallback()
                    return
                }
                self.webView.load(URLRequest(url: url))
            }
        }
    }

    private func loadFallback() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WardrobeModWeb") else {
            return
        }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func refreshAppliedState(version: String? = nil) {
        _ = version
        let receipt = DevicePatchService.latestReceipt(projectID: WardrobeModTarget.projectID)
        // Consider applied if there is any receipt for this project (single-mod tab).
        let applied = receipt != nil
        let js = "window.__wardrobeSetApplied && window.__wardrobeSetApplied(\(applied ? "true" : "false"));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshAppliedState()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "wardrobeMod",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        switch action {
        case "apply":
            handleApply(body)
        case "restore":
            handleRestore(body)
        default:
            break
        }
    }

    private func handleApply(_ body: [String: Any]) {
        let version = (body["version"] as? String) ?? "ios-normal"
        pendingApplyVersion = version
        guard let target = WardrobeModTarget.target(for: version) else {
            sendResult(type: "apply", ok: false, message: "Versión no soportada para aplicar.")
            return
        }
        guard let b64 = body["dataBase64"] as? String,
              let data = Data(base64Encoded: b64) else {
            sendResult(type: "apply", ok: false, message: "No se recibió el archivo del mod.")
            return
        }
        let fileName = (body["fileName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "mod.bundle"

        Task.detached(priority: .userInitiated) {
            do {
                // Si ya hay un recibo previo de este mod, restaurar antes de aplicar de nuevo.
                if let existing = DevicePatchService.latestReceipt(projectID: WardrobeModTarget.projectID) {
                    try DevicePatchService.restore(receipt: existing, allowChangedTargets: true)
                }

                let rule = PatchRule(
                    bundleID: target.bundleID,
                    relativePath: target.relativePath,
                    replacementFilename: fileName,
                    replacementData: data
                )
                let project = PatchProject(
                    id: WardrobeModTarget.projectID,
                    name: "Alok Wardrobe",
                    author: "Wardrobe",
                    isPrivate: false,
                    createdAt: Date(),
                    updatedAt: Date(),
                    bundleIdentifiers: [target.bundleID],
                    directories: [],
                    rules: [rule]
                )
                _ = try DevicePatchService.apply(project: project)
                await MainActor.run {
                    self.sendResult(type: "apply", ok: true, message: "Mod aplicado correctamente.")
                    self.refreshAppliedState(version: version)
                }
            } catch {
                await MainActor.run {
                    self.sendResult(type: "apply", ok: false, message: String(describing: error))
                }
            }
        }
    }

    private func handleRestore(_ body: [String: Any]) {
        Task.detached(priority: .userInitiated) {
            do {
                guard let receipt = DevicePatchService.latestReceipt(projectID: WardrobeModTarget.projectID) else {
                    await MainActor.run {
                        self.sendResult(type: "restore", ok: false, message: "No hay un mod aplicado para restaurar.")
                        self.refreshAppliedState()
                    }
                    return
                }
                try DevicePatchService.restore(receipt: receipt, allowChangedTargets: true)
                await MainActor.run {
                    self.sendResult(type: "restore", ok: true, message: "Mod restaurado correctamente.")
                    self.refreshAppliedState()
                }
            } catch {
                await MainActor.run {
                    self.sendResult(type: "restore", ok: false, message: String(describing: error))
                }
            }
        }
    }

    private func sendResult(type: String, ok: Bool, message: String) {
        let payload: [String: Any] = ["type": type, "ok": ok, "message": message]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.dispatchEvent(new CustomEvent('wardrobe-native-result',{detail:\(json)}));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

private struct WardrobeModWebView: UIViewRepresentable {
    let model: WardrobeModWebModel

    func makeUIView(context: Context) -> WKWebView {
        model.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
