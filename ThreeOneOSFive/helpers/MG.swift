import Foundation

// Helper stubs kept for compile compatibility with lightweight discovery hooks.
// Real MG token access is provided by exploit/MGTokenAccess.{h,m} (ObjC) from 78c0a3e.

enum MGTokenMode: Int {
    case unknown = 0
    case legacy = 1
    case race = 2
    case failed = 3
}

var currentTokenMode: MGTokenMode = .unknown
var cachesReadable: Bool = false
var cachesWritable: Bool = false
var raceAttempted: Bool = false

func wq_discover_ls_store() -> Bool {
    let internalDaemon = "/private/var/mobile/Containers/Data/InternalDaemon"
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: internalDaemon, isDirectory: &isDir), isDir.boolValue else {
        return false
    }
    guard let enumerator = fm.enumerator(atPath: internalDaemon) else { return false }
    while let name = enumerator.nextObject() as? String {
        if name.hasSuffix(".csstore") {
            print("(bs) LS store discovered via daemon listing: \(internalDaemon)")
            return true
        }
    }
    return false
}

func wq_ls_container_paths() -> Int {
    return 0
}

func wq_display_names_loaded() -> Bool {
    return currentTokenMode != .unknown
}

func wq_load_display_names() {
    _ = wq_discover_ls_store()
}

func wq_display_names_reset_miss() {
}

func wq_hotdog_entitled() -> Bool {
    return false
}

enum WQAccessRoute: Int {
    case auto = 0
    case preferHotdog = 1
    case worseQueryOnly = 2
}

var currentAccessRoute: WQAccessRoute = .auto

func setAccessRoute(_ route: WQAccessRoute) {
    currentAccessRoute = route
}

func checkBundleID(_ bundleID: String) -> Bool {
    return bundleID.hasPrefix("com.apple.mobile") || bundleID.hasPrefix("com.yangjiii")
}
