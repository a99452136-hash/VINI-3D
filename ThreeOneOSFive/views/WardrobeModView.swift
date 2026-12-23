import SwiftUI
import WebKit
import UIKit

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
        NavigationStack {
            WardrobeModWebView(model: model)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle("Mod Alok")
                .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { model.refreshAppliedState() }
    }
}

/// Sirve los archivos del bundle WardrobeModWeb por un esquema custom.
/// Esto evita las restricciones de file:// en WKWebView (módulos ES, fetch, workers).
private final class WardrobeSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }

        let rawPath = url.path.removingPercentEncoding ?? url.path
        let relative = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        let resolved = relative.isEmpty ? "index.html" : relative
        let fileURL = root.appendingPathComponent(resolved).standardizedFileURL

        // Evita salir del directorio raíz.
        guard fileURL.path.hasPrefix(root.path) else {
            respondNotFound(urlSchemeTask, url: url)
            return
        }

        do {
            let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            let mime = Self.mimeType(for: fileURL.pathExtension)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": mime,
                    "Content-Length": String(data.count),
                    "Access-Control-Allow-Origin": "*",
                    "Cache-Control": "no-cache"
                ]
            )!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            respondNotFound(urlSchemeTask, url: url)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func respondNotFound(_ task: WKURLSchemeTask, url: URL) {
        let body = Data("Not found".utf8)
        let response = HTTPURLResponse(
            url: url,
            statusCode: 404,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/plain; charset=utf-8", "Content-Length": String(body.count)]
        )!
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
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
    private var pendingApplyVersion: String?

    override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let controller = WKUserContentController()
        let script = WKUserScript(
            source: "window.__WARDROBE_APP_MODE__ = true;",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        controller.addUserScript(script)
        config.userContentController = controller

        if let root = Bundle.main.url(forResource: "WardrobeModWeb", withExtension: nil) {
            config.setURLSchemeHandler(WardrobeSchemeHandler(root: root), forURLScheme: "wardrobe-app")
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = UIColor.systemBackground
        webView.scrollView.backgroundColor = UIColor.systemBackground
        self.webView = webView
        super.init()
        controller.add(self, name: "wardrobeMod")
        webView.navigationDelegate = self
        load()
    }

    func load() {
        // Carga por esquema custom para evitar restricciones CORS/file:// con módulos ES, fetch y workers.
        if Bundle.main.url(forResource: "WardrobeModWeb", withExtension: nil) != nil,
           let url = URL(string: "wardrobe-app://local/index.html") {
            webView.load(URLRequest(url: url))
            return
        }

        // Fallback (no esperado): carga directa por file URL.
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
