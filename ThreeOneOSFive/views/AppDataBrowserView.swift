import SwiftUI
import UIKit

struct AppDataBrowserView: View {
    @Binding private var tabSession: FilesTabSession
    @StateObject private var browser = WQAppsBrowserHolder()

    init(tabSession: Binding<FilesTabSession>) {
        _tabSession = tabSession
    }

    var body: some View {
        WQAppsBrowserView(controller: browser.controller)
            .ignoresSafeArea()
    }
}

/// Keeps one Apps browser for the life of the Files tab. Rebuilding it on
/// every tab switch restarted its scan and piled work on its I/O queue,
/// which is what made quick switching feel frozen.
private final class WQAppsBrowserHolder: ObservableObject {
    let controller: UIViewController = WQIntegratedMakeAppsBrowser()
}

private struct WQAppsBrowserView: UIViewControllerRepresentable {
    let controller: UIViewController

    func makeUIViewController(context: Context) -> UIViewController {
        return controller
    }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

struct BrowserAppIcon: View {
    let app: InstalledApp
    @State private var resolvedIcon: UIImage?
    @State private var didRequestIcon = false

    init(app: InstalledApp) {
        self.app = app
        _resolvedIcon = State(initialValue: app.icon)
    }

    var body: some View {
        Group {
            if let resolvedIcon {
                Image(uiImage: resolvedIcon)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "app")
                    .font(.system(size: AppTheme.rowIconSize, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: AppTheme.appIconSize, height: AppTheme.appIconSize)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
        .onAppear {
            guard resolvedIcon == nil, !didRequestIcon else { return }
            didRequestIcon = true
            let bundleID = app.bundleID
            DispatchQueue.global(qos: .utility).async {
                let icon = iconForBundleID(bundleID)
                DispatchQueue.main.async {
                    resolvedIcon = icon
                }
            }
        }
    }
}
