import CryptoKit
import Foundation
import UIKit
import Darwin

struct KernelDirectoryEntry: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let size: Int64
    let mode: UInt16
    let uid: UInt32
    let gid: UInt32

    var id: String { path }
    var permissionsText: String { String(format: "%03o", Int(mode & 0o777)) }
}

struct KernelBundleApp: Identifiable, Hashable {
    let bundleID: String
    let displayName: String
    let version: String
    let appPath: String

    var id: String { appPath }
}

/// Optional, additive kernel access for the app bundle path
/// (/private/var/containers/Bundle/Application/...), backed by the Terminus
/// engine (iOS 27.0-27.2.1, builds 24A*/24B*). The existing userland/data
/// container protocols remain the primary path; every method here returns
/// nil/false without changing anything when the kernel route is unavailable.
enum KRWAccessProvider {
    private static let lock = NSRecursiveLock()
    private static var sandboxEscaped = false
    private static var bundlePathCache: [String: String] = [:]
    private static var dataContainerCache: [String: String]?
    private static var windowObserverTokens: [NSObjectProtocol] = []
    private static var windowHooksInstalled = false

    private static let bundleContainersRoot = "/private/var/containers/Bundle/Application"
    private static let dataContainersRoot = "/private/var/mobile/Containers/Data/Application"

    // MARK: - Capability / status

    static var isSupported: Bool {
#if targetEnvironment(simulator)
        return false
#else
        return terminus_os_supported()
#endif
    }

    static func currentStatusLine() -> String {
        let build = AppInfo.osBuild
        let machine = AppInfo.machineName
        let supported = isSupported
        var active = false
        if lock.lock(before: Date(timeIntervalSinceNow: 0.05)) {
            active = sandboxEscaped || outsideWriteTest()
            lock.unlock()
        }
        let window = terminus_bundle_window_is_open() != 0
        return "[kernel] build=\(build) machine=\(machine) supported=\(supported ? "true" : "false") escaped=\(active ? "true" : "false") bundle_window=\(window ? "open" : "closed")"
    }

    // MARK: - Public optional fallback methods

    /// Reads Info.plist of an installed app bundle. Without `allowKernelRun`
    /// (the default) only cached/already-consumed kernel tokens are used, so
    /// routine userland paths are never delayed by a full kernel run.
    static func tryReadBundleInfoPlist(bundleID: String, allowKernelRun: Bool = false) -> Data? {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return nil }
        defer { lock.unlock() }
        return readBundleInfoPlistLocked(bundleID: bundleID, allowKernelRun: allowKernelRun).data
    }

    /// Resolves the .app path of an installed app. LaunchServices is queried
    /// first; a sandbox-escaped directory scan is only a fallback.
    static func tryResolveBundleRootPath(bundleID: String, allowKernelRun: Bool = false) -> String? {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else {
            if let raw = wq_bundle_path_for_id(bundleID) as String? {
                let path = ContainerDiscoveryMerger.canonicalPath(raw)
                if path.hasSuffix(".app") { return path }
            }
            return nil
        }
        defer { lock.unlock() }
        return resolveBundleRootPathLocked(bundleID: bundleID, allowKernelRun: allowKernelRun)
    }

    static func tryIsBundleAccessible(bundleID: String, allowKernelRun: Bool = false) -> Bool {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return false }
        defer { lock.unlock() }
        guard let path = resolveBundleRootPathLocked(bundleID: bundleID, allowKernelRun: allowKernelRun) else {
            return false
        }
        return directoryReadable(path)
    }

    /// Resolves a data container through a sandbox-escaped metadata scan.
    /// This is a fallback only; userland resolution stays primary.
    static func tryResolveBundleContainer(bundleID: String, allowKernelRun: Bool = false) -> String? {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return nil }
        defer { lock.unlock() }
        if let cached = dataContainerCache?[bundleID] { return cached }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else { return nil }
        let map = dataContainerMapLocked(force: dataContainerCache == nil)
        return map[bundleID]
    }

    /// Reads the Info.plist metadata of every installed app bundle using the
    /// cached/current sandbox tokens. Additive fallback for the userland
    /// bundle metadata catalog; empty when the kernel route is unavailable.
    static func tryBundleMetadataCatalog(allowKernelRun: Bool = false) -> [String: ApplicationBundleMetadata] {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return [:] }
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else { return [:] }
        scanBundlePathsLocked(overrideExisting: true)
        var catalog: [String: ApplicationBundleMetadata] = [:]
        for (bundleID, path) in bundlePathCache {
            guard let data = readFile(path + "/Info.plist").data,
                  let metadata = ApplicationBundleMetadataReader.metadata(from: data) else {
                continue
            }
            catalog[metadata.bundleID] = metadata
        }
        return catalog
    }

    /// Writes a file inside an app bundle using the Terminus bundle window.
    /// The window is always closed before returning. Returns false, without
    /// modifying anything, on unsupported builds or any failed step.
    static func tryWritePatch(path: String, data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let target = ContainerDiscoveryMerger.canonicalPath(path)
        guard target.hasPrefix("/private/var/containers/Bundle/") else {
            log("[kernel] bundle write rejected: path outside bundle root: \(target)")
            return false
        }
        guard canUseSandboxLocked(allowKernelRun: true) else {
            log("[kernel] bundle write skipped: sandbox escape unavailable")
            return false
        }
        installWindowHooksIfNeeded()

        let parent = (target as NSString).deletingLastPathComponent
        var parentInfo = stat()
        if lstat(parent, &parentInfo) != 0 {
            let code = errno
            log("[kernel] bundle write failed path=\(target) reason=parent_missing parent=\(parent) errno=\(code)")
            return false
        }
        let parentType = UInt32(parentInfo.st_mode) & UInt32(S_IFMT)
        if parentType == UInt32(S_IFLNK) {
            log("[kernel] bundle write failed path=\(target) reason=parent_symlink parent=\(parent)")
            return false
        }
        if parentType != UInt32(S_IFDIR) {
            log("[kernel] bundle write failed path=\(target) reason=parent_not_directory parent=\(parent)")
            return false
        }
        var targetInfo = stat()
        if lstat(target, &targetInfo) == 0 {
            let targetType = UInt32(targetInfo.st_mode) & UInt32(S_IFMT)
            if targetType == UInt32(S_IFDIR) {
                log("[kernel] bundle write failed path=\(target) reason=target_is_directory")
                return false
            }
            if targetType == UInt32(S_IFLNK) {
                log("[kernel] bundle write failed path=\(target) reason=target_symlink")
                return false
            }
        }
        var ownershipTargets: [String] = []
        for candidate in [target, parent] where !candidate.isEmpty {
            var info = stat()
            if lstat(candidate, &info) == 0, info.st_uid != getuid() {
                ownershipTargets.append(candidate)
            }
        }
        if !ownershipTargets.isEmpty {
            let changed = terminus_take_ownership(ownershipTargets)
            if changed < 0 {
                let reason = cString(terminus_ownership_error())
                log("[kernel] bundle ownership failed for \(target): \(reason.isEmpty ? "unknown" : reason)")
                return false
            }
        }

        let opened = terminus_bundle_window(1)
        guard opened == 1 || terminus_bundle_window_is_open() != 0 else {
            let reason = cString(terminus_ownership_error())
            log("[kernel] bundle window open failed: \(reason.isEmpty ? "unknown" : reason)")
            return false
        }
        defer {
            if terminus_bundle_window_is_open() != 0 {
                let closed = terminus_bundle_window(0)
                if closed != 1 && terminus_bundle_window_is_open() != 0 {
                    log("[kernel] WARNING: bundle window did not close")
                }
            }
        }

        do {
            try data.write(to: URL(fileURLWithPath: target), options: [.atomic])
            log("[kernel] bundle write ok path=\(target) bytes=\(data.count)")
            return true
        } catch {
            log("[kernel] bundle write failed path=\(target) error=\(error.localizedDescription)")
            return false
        }
    }

    /// Streams a local file into a bundle target through the Terminus bundle
    /// window without loading the whole payload into memory. Used for large
    /// kernel patch replacements and restores.
    static func tryWritePatchFromFile(path: String, sourceFileURL: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let target = ContainerDiscoveryMerger.canonicalPath(path)
        guard target.hasPrefix("/private/var/containers/Bundle/") else {
            log("[kernel] bundle write rejected: path outside bundle root: \(target)")
            return false
        }
        guard canUseSandboxLocked(allowKernelRun: true) else {
            log("[kernel] bundle write skipped: sandbox escape unavailable")
            return false
        }
        installWindowHooksIfNeeded()

        let sourceFD = open(sourceFileURL.path, O_RDONLY)
        guard sourceFD >= 0 else {
            let code = errno
            log("[kernel] bundle write failed path=\(target) reason=source_open_failed source=\(sourceFileURL.path) errno=\(code)")
            return false
        }
        defer { close(sourceFD) }
        var sourceInfo = stat()
        guard fstat(sourceFD, &sourceInfo) == 0,
              (UInt32(sourceInfo.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            log("[kernel] bundle write failed path=\(target) reason=source_not_regular_file source=\(sourceFileURL.path)")
            return false
        }

        let parent = (target as NSString).deletingLastPathComponent
        var parentInfo = stat()
        if lstat(parent, &parentInfo) != 0 {
            let code = errno
            log("[kernel] bundle write failed path=\(target) reason=parent_missing parent=\(parent) errno=\(code)")
            return false
        }
        let parentType = UInt32(parentInfo.st_mode) & UInt32(S_IFMT)
        if parentType == UInt32(S_IFLNK) {
            log("[kernel] bundle write failed path=\(target) reason=parent_symlink parent=\(parent)")
            return false
        }
        if parentType != UInt32(S_IFDIR) {
            log("[kernel] bundle write failed path=\(target) reason=parent_not_directory parent=\(parent)")
            return false
        }
        var targetInfo = stat()
        if lstat(target, &targetInfo) == 0 {
            let targetType = UInt32(targetInfo.st_mode) & UInt32(S_IFMT)
            if targetType == UInt32(S_IFDIR) {
                log("[kernel] bundle write failed path=\(target) reason=target_is_directory")
                return false
            }
            if targetType == UInt32(S_IFLNK) {
                log("[kernel] bundle write failed path=\(target) reason=target_symlink")
                return false
            }
        }
        var ownershipTargets: [String] = []
        for candidate in [target, parent] where !candidate.isEmpty {
            var info = stat()
            if lstat(candidate, &info) == 0, info.st_uid != getuid() {
                ownershipTargets.append(candidate)
            }
        }
        if !ownershipTargets.isEmpty {
            let changed = terminus_take_ownership(ownershipTargets)
            if changed < 0 {
                let reason = cString(terminus_ownership_error())
                log("[kernel] bundle ownership failed for \(target): \(reason.isEmpty ? "unknown" : reason)")
                return false
            }
        }

        let opened = terminus_bundle_window(1)
        guard opened == 1 || terminus_bundle_window_is_open() != 0 else {
            let reason = cString(terminus_ownership_error())
            log("[kernel] bundle window open failed: \(reason.isEmpty ? "unknown" : reason)")
            return false
        }
        defer {
            if terminus_bundle_window_is_open() != 0 {
                let closed = terminus_bundle_window(0)
                if closed != 1 && terminus_bundle_window_is_open() != 0 {
                    log("[kernel] WARNING: bundle window did not close")
                }
            }
        }

        let dstFD = open(target, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard dstFD >= 0 else {
            let code = errno
            log("[kernel] bundle write failed path=\(target) reason=open_failed errno=\(code)")
            return false
        }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var total: Int64 = 0
        var copyError: Int32 = 0
        copyLoop: while true {
            let count = buffer.withUnsafeMutableBytes { read(sourceFD, $0.baseAddress, $0.count) }
            if count > 0 {
                var offset = 0
                while offset < count {
                    let written = buffer.withUnsafeBytes {
                        write(dstFD, $0.baseAddress!.advanced(by: offset), count - offset)
                    }
                    if written > 0 {
                        offset += written
                    } else if written < 0 && errno == EINTR {
                        continue
                    } else {
                        copyError = errno == 0 ? EIO : errno
                        break copyLoop
                    }
                }
                total += Int64(count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                copyError = errno == 0 ? EIO : errno
                break
            }
        }
        if copyError != 0 {
            close(dstFD)
            log("[kernel] bundle write failed path=\(target) reason=copy_failed errno=\(copyError) bytes=\(total)")
            return false
        }
        if fsync(dstFD) != 0 {
            let code = errno
            close(dstFD)
            log("[kernel] bundle write failed path=\(target) reason=fsync_failed errno=\(code) bytes=\(total)")
            return false
        }
        if close(dstFD) != 0 {
            let code = errno
            log("[kernel] bundle write failed path=\(target) reason=close_failed errno=\(code) bytes=\(total)")
            return false
        }
        log("[kernel] bundle write ok path=\(target) bytes=\(total)")
        return true
    }

    /// Streams a file from an app bundle into a local app-sandbox file (used
    /// for large backups). Never loads the whole file into memory.
    static func copyBundleFileToLocal(
        path: String,
        localURL: URL,
        allowKernelRun: Bool = false
    ) -> (bytes: Int64, error: Int32) {
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard canonical.hasPrefix("/private/var/containers/Bundle/") else {
            return (0, EPERM)
        }
        lock.lock()
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else {
            return (0, EACCES)
        }
        var info = stat()
        guard lstat(canonical, &info) == 0 else {
            return (0, errno)
        }
        let fileType = UInt32(info.st_mode) & UInt32(S_IFMT)
        if fileType == UInt32(S_IFDIR) {
            return (0, EISDIR)
        }
        if fileType != UInt32(S_IFREG) {
            return (0, EINVAL)
        }
        let sourceFD = open(canonical, O_RDONLY)
        guard sourceFD >= 0 else {
            return (0, errno)
        }
        defer { close(sourceFD) }
        let destFD = open(localURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard destFD >= 0 else {
            return (0, errno)
        }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var total: Int64 = 0
        var copyError: Int32 = 0
        copyLoop: while true {
            let count = buffer.withUnsafeMutableBytes { read(sourceFD, $0.baseAddress, $0.count) }
            if count > 0 {
                var offset = 0
                while offset < count {
                    let written = buffer.withUnsafeBytes {
                        write(destFD, $0.baseAddress!.advanced(by: offset), count - offset)
                    }
                    if written > 0 {
                        offset += written
                    } else if written < 0 && errno == EINTR {
                        continue
                    } else {
                        copyError = errno == 0 ? EIO : errno
                        break copyLoop
                    }
                }
                total += Int64(count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                copyError = errno == 0 ? EIO : errno
                break
            }
        }
        if copyError == 0 && fsync(destFD) != 0 {
            copyError = errno == 0 ? EIO : errno
        }
        if close(destFD) != 0 && copyError == 0 {
            copyError = errno == 0 ? EIO : errno
        }
        if copyError != 0 {
            unlink(localURL.path)
            return (total, copyError)
        }
        return (total, 0)
    }

    /// Computes size and SHA-256 of a bundle file with streaming reads through
    /// the kernel-enabled process state. Used to verify writes/restores
    /// without loading the file into memory.
    static func digestBundleFile(
        path: String,
        allowKernelRun: Bool = false
    ) -> (digest: String?, size: Int64, error: Int32) {
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard canonical.hasPrefix("/private/var/containers/Bundle/") else {
            return (nil, 0, EPERM)
        }
        lock.lock()
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else {
            return (nil, 0, EACCES)
        }
        var info = stat()
        guard lstat(canonical, &info) == 0 else {
            return (nil, 0, errno)
        }
        let fileType = UInt32(info.st_mode) & UInt32(S_IFMT)
        if fileType == UInt32(S_IFDIR) {
            return (nil, 0, EISDIR)
        }
        if fileType != UInt32(S_IFREG) {
            return (nil, 0, EINVAL)
        }
        let fd = open(canonical, O_RDONLY)
        guard fd >= 0 else {
            return (nil, 0, errno)
        }
        defer { close(fd) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var total: Int64 = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                hasher.update(data: Data(buffer[0..<count]))
                total += Int64(count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return (nil, total, errno == 0 ? EIO : errno)
            }
        }
        return (hexString(hasher.finalize()), total, 0)
    }

    private static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Deletes a file inside an app bundle using the Terminus bundle window.
    /// Used to roll back newly-created patch targets. The window is always
    /// closed before returning.
    static func tryDeleteBundleFile(path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let target = ContainerDiscoveryMerger.canonicalPath(path)
        guard target.hasPrefix("/private/var/containers/Bundle/") else {
            log("[kernel] bundle delete rejected: path outside bundle root: \(target)")
            return false
        }
        guard canUseSandboxLocked(allowKernelRun: true) else {
            log("[kernel] bundle delete skipped: sandbox escape unavailable")
            return false
        }
        if access(target, F_OK) != 0 && errno == ENOENT {
            return true
        }
        installWindowHooksIfNeeded()

        let parent = (target as NSString).deletingLastPathComponent
        var ownershipTargets: [String] = []
        for candidate in [target, parent] where !candidate.isEmpty {
            var info = stat()
            if lstat(candidate, &info) == 0, info.st_uid != getuid() {
                ownershipTargets.append(candidate)
            }
        }
        if !ownershipTargets.isEmpty {
            let changed = terminus_take_ownership(ownershipTargets)
            if changed < 0 {
                let reason = cString(terminus_ownership_error())
                log("[kernel] bundle delete ownership failed for \(target): \(reason.isEmpty ? "unknown" : reason)")
                return false
            }
        }

        let opened = terminus_bundle_window(1)
        guard opened == 1 || terminus_bundle_window_is_open() != 0 else {
            let reason = cString(terminus_ownership_error())
            log("[kernel] bundle delete window open failed: \(reason.isEmpty ? "unknown" : reason)")
            return false
        }
        defer {
            if terminus_bundle_window_is_open() != 0 {
                let closed = terminus_bundle_window(0)
                if closed != 1 && terminus_bundle_window_is_open() != 0 {
                    log("[kernel] WARNING: bundle window did not close")
                }
            }
        }

        if unlink(target) == 0 || errno == ENOENT {
            log("[kernel] bundle delete ok path=\(target)")
            return true
        }
        let code = errno
        log("[kernel] bundle delete failed path=\(target) errno=\(code)")
        return false
    }

    /// Returns lstat metadata for a path inside the bundle root using the
    /// kernel-enabled process state. Used to validate patch targets before
    /// opening the bundle window.
    static func bundlePathInfo(
        path: String,
        allowKernelRun: Bool = false
    ) -> (exists: Bool, isDirectory: Bool, isSymbolicLink: Bool, error: Int32) {
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard canonical.hasPrefix("/private/var/containers/Bundle/") else {
            return (false, false, false, EPERM)
        }
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else {
            return (false, false, false, EDEADLK)
        }
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else {
            return (false, false, false, EACCES)
        }
        var info = stat()
        guard lstat(canonical, &info) == 0 else {
            return (false, false, false, errno)
        }
        let fileType = UInt32(info.st_mode) & UInt32(S_IFMT)
        return (
            true,
            fileType == UInt32(S_IFDIR),
            fileType == UInt32(S_IFLNK),
            0
        )
    }

    // MARK: - Diagnostics probe ("Probar descubrimiento")

    /// Runs the explicit kernel diagnostic: consumes cached tokens when they
    /// exist, otherwise performs the full Terminus sandbox escape, then checks
    /// real bundle reads and compares the userland result captured before it.
    static func diagnosticsProbe(bundleIDs: [String]) -> [String] {
        var lines: [String] = []
        func add(_ text: String) {
            let line = text.hasPrefix("[kernel]") ? text : "[kernel] " + text
            lines.append(line)
            log(line)
        }

        let build = AppInfo.osBuild
        let machine = AppInfo.machineName
        let supported = isSupported
        add("os_build=\(build) machine=\(machine) supported=\(supported ? "true" : "false")")
        guard supported else {
            add("disabled: Terminus kernel access requires iOS 27.0-27.2.1 (builds 24A*/24B*)")
            return lines
        }

        // Capture the primary (userland) result before the process receives
        // any sandbox token, so the comparison is meaningful.
        var precheck: [String: (path: String?, data: Data?, error: Int32)] = [:]
        for bundleID in bundleIDs {
            let raw = wq_bundle_path_for_id(bundleID) as String?
            let path = raw.map { ContainerDiscoveryMerger.canonicalPath($0) }
            if let path = path {
                let read = readFile(path + "/Info.plist")
                precheck[bundleID] = (path, read.data, read.error)
            } else {
                precheck[bundleID] = (nil, nil, ENOENT)
            }
        }

        lock.lock()
        defer { lock.unlock() }

        add("tokens_cached=\(cachedTokensValid() ? "true" : "false")")
        let startedActive = sandboxEscaped || outsideWriteTest()
        if startedActive {
            sandboxEscaped = true
            add("sandbox_escape=already_active")
        } else if terminus_consume_cached_tokens() {
            sandboxEscaped = true
            add("cached_tokens_consume=ok")
        } else {
            add("cached_tokens_consume=fail")
            add("sandbox_escape=starting (Terminus ANE; first run may download the exact kernelcache)")
            let rc = terminus_sandbox_escape()
            let status = cString(terminus_last_status())
            add("sandbox_escape_rc=\(rc) status=\(status.isEmpty ? "none" : status)")
            if rc == 0 {
                sandboxEscaped = true
            }
        }
        let writeOK = outsideWriteTest()
        if sandboxEscaped && !writeOK {
            add("WARNING: sandbox escape reported but outside write test failed")
        }
        add("outside_write=\(writeOK ? "ok" : "fail")")
        add("bundle_root=\(directoryReadable(bundleContainersRoot) ? "readable" : "denied")")
        add("bundle_window=\(terminus_bundle_window_is_open() != 0 ? "open" : "closed")")
        installWindowHooksIfNeeded()

        let dataMap = (sandboxEscaped || writeOK) ? dataContainerMapLocked(force: dataContainerCache == nil) : [:]

        for bundleID in bundleIDs {
            add("bundle=\(bundleID)")
            let pre = precheck[bundleID]
            if let prePath = pre?.path {
                if let data = pre?.data, let meta = ApplicationBundleMetadataReader.metadata(from: data) {
                    add("  userland_app_path=\(prePath)")
                    add("  userland_info_plist=ok size=\(data.count) id=\(meta.bundleID) name=\(meta.displayName) version=\(meta.version)")
                } else {
                    add("  userland_app_path=\(prePath)")
                    add("  userland_info_plist=fail errno=\(pre?.error ?? ENOENT)")
                }
            } else {
                add("  userland_app_path=nil")
                add("  userland_info_plist=fail errno=\(pre?.error ?? ENOENT)")
            }

            let resolved = resolveBundleRootPathLocked(bundleID: bundleID, allowKernelRun: false)
            add("  kernel_app_path=\(resolved ?? "nil")")
            if let resolved = resolved {
                let read = readFile(resolved + "/Info.plist")
                if let data = read.data, let meta = ApplicationBundleMetadataReader.metadata(from: data) {
                    add("  kernel_info_plist=ok size=\(data.count) id=\(meta.bundleID) name=\(meta.displayName) version=\(meta.version)")
                } else {
                    add("  kernel_info_plist=fail errno=\(read.error)")
                }
                add("  kernel_bundle_dir=\(directoryReadable(resolved) ? "readable" : "denied")")
            } else {
                add("  kernel_info_plist=fail (no bundle path)")
                add("  kernel_bundle_dir=denied")
            }
            add("  kernel_data_container=\(dataMap[bundleID] ?? "nil")")
        }

        let window = terminus_bundle_window_is_open() != 0
        if window {
            add("bundle_window_after=open (left unchanged by read-only probe)")
        }
        let tail = cString(terminus_log_tail())
        if !tail.isEmpty {
            let tailLines = tail.split(separator: "\n").suffix(16)
            add("engine_log_tail_lines=\(tailLines.count)")
            for line in tailLines {
                add("  | \(line)")
            }
        }
        return lines
    }

    // MARK: - Experimental kernel bundle browser

    static var bundleContainersRootPath: String { bundleContainersRoot }

    /// True when Terminus sandbox escape has made this process able to read
    /// and write outside its container in the current boot.
    static var isKernelActive: Bool {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return false }
        defer { lock.unlock() }
        if sandboxEscaped { return true }
        if isSupported && outsideWriteTest() {
            sandboxEscaped = true
            installWindowHooksIfNeeded()
            return true
        }
        return false
    }

    /// Explicit activation used by the experimental Bundle tab. Consumes
    /// cached tokens when available, otherwise runs the full Terminus
    /// sandbox escape. Refuses to run on unsupported builds.
    @discardableResult
    static func activateKernelAccess() -> (ok: Bool, message: String) {
        lock.lock()
        defer { lock.unlock() }
        guard isSupported else {
            return (false, "unsupported: Terminus requires iOS 27.0-27.2.1 (builds 24A*/24B*)")
        }
        if sandboxEscaped || outsideWriteTest() {
            sandboxEscaped = true
            installWindowHooksIfNeeded()
            return (true, "already active")
        }
        if terminus_consume_cached_tokens() {
            sandboxEscaped = true
            installWindowHooksIfNeeded()
            return (true, "cached tokens consumed")
        }
        log("[kernel] browser: starting Terminus sandbox escape (build=\(AppInfo.osBuild) machine=\(AppInfo.machineName))")
        let rc = terminus_sandbox_escape()
        let status = cString(terminus_last_status())
        let writeOK = outsideWriteTest()
        if rc == 0 && writeOK {
            sandboxEscaped = true
            installWindowHooksIfNeeded()
            log("[kernel] browser: sandbox escape OK (\(status.isEmpty ? "tokens consumed" : status))")
            return (true, status.isEmpty ? "sandbox escape ok" : status)
        }
        log("[kernel] browser: sandbox escape FAILED rc=\(rc) status=\(status.isEmpty ? "none" : status) outside_write=\(writeOK ? "ok" : "fail")")
        let tail = cString(terminus_log_tail())
        for line in tail.split(separator: "\n").suffix(10) {
            log("[kernel][tail] \(line)")
        }
        return (false, "rc=\(rc) status=\(status.isEmpty ? "none" : status) outside_write=\(writeOK ? "ok" : "fail")")
    }

    /// Resolves an installed app's .app path strictly through the kernel
    /// bundle scan (never LaunchServices/userland WQ).
    static func resolveBundlePathWithKernel(
        bundleID: String,
        allowKernelRun: Bool = false
    ) -> (path: String?, error: Int32) {
        let result = listInstalledBundles(allowKernelRun: allowKernelRun)
        if let match = result.apps.first(where: { $0.bundleID == bundleID }) {
            return (match.appPath, 0)
        }
        if result.error != 0 {
            return (nil, result.error)
        }
        return (nil, ENOENT)
    }

    /// Lists installed app bundles by reading Info.plist through the
    /// kernel-enabled process. Never updates the userland browser state.
    static func listInstalledBundles(allowKernelRun: Bool = false) -> (apps: [KernelBundleApp], error: Int32) {
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return ([], EDEADLK) }
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else { return ([], EACCES) }
        let root = bundleContainersRoot
        let containerNames: [String]
        do {
            containerNames = try FileManager.default.contentsOfDirectory(atPath: root)
        } catch {
            let code = Int32((error as NSError).code)
            return ([], code == 0 ? EIO : code)
        }
        var apps: [KernelBundleApp] = []
        for container in containerNames where UUID(uuidString: container) != nil {
            let containerPath = root + "/" + container
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: containerPath) else { continue }
            for child in children where child.hasSuffix(".app") {
                let appPath = containerPath + "/" + child
                guard let data = readFile(appPath + "/Info.plist").data,
                      let meta = ApplicationBundleMetadataReader.metadata(from: data) else { continue }
                apps.append(KernelBundleApp(
                    bundleID: meta.bundleID,
                    displayName: meta.displayName,
                    version: meta.version,
                    appPath: appPath
                ))
            }
        }
        apps.sort {
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.appPath < $1.appPath
        }
        return (apps, 0)
    }

    /// Lists a directory using only the kernel-enabled process state.
    static func listDirectory(path: String, allowKernelRun: Bool = false) -> (entries: [KernelDirectoryEntry], error: Int32) {
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return ([], EDEADLK) }
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else { return ([], EACCES) }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: canonical)
        } catch {
            let code = Int32((error as NSError).code)
            return ([], code == 0 ? EIO : code)
        }
        var entries: [KernelDirectoryEntry] = []
        entries.reserveCapacity(names.count)
        for name in names {
            let fullPath = (canonical as NSString).appendingPathComponent(name)
            var info = stat()
            guard lstat(fullPath, &info) == 0 else { continue }
            let fileType = UInt32(info.st_mode) & UInt32(S_IFMT)
            entries.append(KernelDirectoryEntry(
                name: name,
                path: fullPath,
                isDirectory: fileType == UInt32(S_IFDIR),
                isSymbolicLink: fileType == UInt32(S_IFLNK),
                size: Int64(info.st_size),
                mode: UInt16(info.st_mode),
                uid: UInt32(info.st_uid),
                gid: UInt32(info.st_gid)
            ))
        }
        entries.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.name < $1.name
        }
        return (entries, 0)
    }

    /// Reads a file for the experimental browser, capped at maxBytes.
    static func readFileForBrowser(
        path: String,
        maxBytes: Int = 512 * 1024,
        allowKernelRun: Bool = false
    ) -> (data: Data?, totalSize: Int64, truncated: Bool, error: Int32) {
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard lock.lock(before: Date(timeIntervalSinceNow: 0.05)) else { return (nil, 0, false, EDEADLK) }
        defer { lock.unlock() }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else { return (nil, 0, false, EACCES) }
        var info = stat()
        let totalSize = lstat(canonical, &info) == 0 ? Int64(info.st_size) : 0
        let fd = open(canonical, O_RDONLY)
        guard fd >= 0 else { return (nil, totalSize, false, errno) }
        defer { close(fd) }
        let limit = max(0, maxBytes)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var truncated = false
        while data.count < limit {
            let remaining = limit - data.count
            let want = min(buffer.count, remaining)
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, want) }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return (data.isEmpty ? nil : data, totalSize, false, errno)
            }
        }
        if data.count >= limit && limit > 0 {
            var probe: UInt8 = 0
            if read(fd, &probe, 1) > 0 { truncated = true }
        }
        return (data, totalSize, truncated, 0)
    }

    // MARK: - Activation

    private static func canUseSandboxLocked(allowKernelRun: Bool) -> Bool {
        if sandboxEscaped || outsideWriteTest() {
            sandboxEscaped = true
            return true
        }
        guard isSupported else { return false }
        if terminus_consume_cached_tokens() {
            sandboxEscaped = true
            log("[kernel] cached sandbox tokens consumed")
            installWindowHooksIfNeeded()
            return true
        }
        guard allowKernelRun else { return false }
        log("[kernel] starting Terminus sandbox escape (build=\(AppInfo.osBuild) machine=\(AppInfo.machineName))")
        let rc = terminus_sandbox_escape()
        let status = cString(terminus_last_status())
        let writeOK = outsideWriteTest()
        if rc == 0 && writeOK {
            sandboxEscaped = true
            log("[kernel] Terminus sandbox escape OK: \(status.isEmpty ? "tokens consumed" : status)")
            installWindowHooksIfNeeded()
            return true
        }
        log("[kernel] Terminus sandbox escape failed rc=\(rc) status=\(status.isEmpty ? "none" : status) outside_write=\(writeOK ? "ok" : "fail")")
        let tail = cString(terminus_log_tail())
        for line in tail.split(separator: "\n").suffix(10) {
            log("[kernel][tail] \(line)")
        }
        return false
    }

    private static func cachedTokensValid() -> Bool {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let url = documents.appendingPathComponent(".terminus_tokens")
        guard let plist = NSDictionary(contentsOf: url) as? [String: Any],
              let boot = plist["boot"] as? String,
              !boot.isEmpty,
              boot == bootSessionUUID(),
              let tokens = plist["tokens"] as? [String: Any],
              !tokens.isEmpty else {
            return false
        }
        return true
    }

    private static func bootSessionUUID() -> String {
        var value = [CChar](repeating: 0, count: 64)
        var size = value.count - 1
        guard sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0 else { return "" }
        return String(cString: value)
    }

    // MARK: - Bundle / data resolution

    private struct InfoPlistReadResult {
        let data: Data?
        let path: String?
        let error: Int32
    }

    private static func readBundleInfoPlistLocked(bundleID: String, allowKernelRun: Bool) -> InfoPlistReadResult {
        guard let path = resolveBundleRootPathLocked(bundleID: bundleID, allowKernelRun: allowKernelRun) else {
            return InfoPlistReadResult(data: nil, path: nil, error: ENOENT)
        }
        let first = readFile(path + "/Info.plist")
        if let data = first.data {
            return InfoPlistReadResult(data: data, path: path, error: 0)
        }
        // The LaunchServices path can be an earlier install's record. When
        // the sandbox is open, rescan once and retry the live bundle.
        if canUseSandboxLocked(allowKernelRun: false) {
            scanBundlePathsLocked(overrideExisting: true)
            if let better = bundlePathCache[bundleID], better != path {
                let second = readFile(better + "/Info.plist")
                if let data = second.data {
                    return InfoPlistReadResult(data: data, path: better, error: 0)
                }
                return InfoPlistReadResult(data: nil, path: better, error: second.error)
            }
        }
        return InfoPlistReadResult(data: nil, path: path, error: first.error)
    }

    private static func resolveBundleRootPathLocked(bundleID: String, allowKernelRun: Bool) -> String? {
        if let cached = bundlePathCache[bundleID] { return cached }
        if let raw = wq_bundle_path_for_id(bundleID) as String? {
            let path = ContainerDiscoveryMerger.canonicalPath(raw)
            if path.hasSuffix(".app") {
                bundlePathCache[bundleID] = path
                return path
            }
        }
        guard canUseSandboxLocked(allowKernelRun: allowKernelRun) else { return nil }
        scanBundlePathsLocked(overrideExisting: false)
        return bundlePathCache[bundleID]
    }

    private static func scanBundlePathsLocked(overrideExisting: Bool = false) {
        guard let containers = try? FileManager.default.contentsOfDirectory(atPath: bundleContainersRoot) else {
            return
        }
        for container in containers {
            guard UUID(uuidString: container) != nil else { continue }
            let containerPath = bundleContainersRoot + "/" + container
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: containerPath) else { continue }
            for child in children where child.hasSuffix(".app") {
                let appPath = containerPath + "/" + child
                let infoPath = appPath + "/Info.plist"
                guard let read = readFile(infoPath).data,
                      let plist = try? PropertyListSerialization.propertyList(from: read, options: [], format: nil) as? [String: Any],
                      let bundleID = plist["CFBundleIdentifier"] as? String,
                      !bundleID.isEmpty else { continue }
                if overrideExisting || bundlePathCache[bundleID] == nil {
                    bundlePathCache[bundleID] = appPath
                }
            }
        }
    }

    private static func dataContainerMapLocked(force: Bool) -> [String: String] {
        if !force, let cached = dataContainerCache { return cached }
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: dataContainersRoot) else {
            return dataContainerCache ?? [:]
        }
        var map: [String: String] = [:]
        let metadataName = ".com.apple.mobile_container_manager.metadata.plist"
        for dir in dirs {
            guard UUID(uuidString: dir) != nil else { continue }
            let containerPath = dataContainersRoot + "/" + dir
            guard let data = readFile(containerPath + "/" + metadataName).data,
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let bundleID = plist["MCMMetadataIdentifier"] as? String,
                  !bundleID.isEmpty else { continue }
            if map[bundleID] == nil {
                map[bundleID] = containerPath
            }
        }
        if !map.isEmpty {
            dataContainerCache = map
        }
        return map
    }

    // MARK: - Window lifecycle safety

    private static func installWindowHooksIfNeeded() {
        guard !windowHooksInstalled else { return }
        windowHooksInstalled = true
        let install = {
            let names: [Notification.Name] = [
                UIApplication.willResignActiveNotification,
                UIApplication.didEnterBackgroundNotification,
                UIApplication.willTerminateNotification,
            ]
            for name in names {
                let token = NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: nil
                ) { _ in
                    guard terminus_bundle_window_is_open() != 0 else { return }
                    DispatchQueue.global(qos: .userInitiated).async {
                        KRWAccessProvider.lock.lock()
                        defer { KRWAccessProvider.lock.unlock() }
                        if terminus_bundle_window_is_open() != 0 {
                            let closed = terminus_bundle_window(0)
                            log("[kernel] bundle window closed on lifecycle (\(closed))")
                        }
                    }
                }
                KRWAccessProvider.windowObserverTokens.append(token)
            }
        }
        if Thread.isMainThread {
            install()
        } else {
            DispatchQueue.main.async(execute: install)
        }
    }

    // MARK: - Filesystem helpers

    private static func readFile(_ path: String) -> (data: Data?, error: Int32) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return (nil, errno) }
        defer { close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
                if data.count > 8 * 1024 * 1024 { break }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return (nil, errno)
            }
        }
        return (data, 0)
    }

    private static func directoryReadable(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return true
    }

    private static func outsideWriteTest() -> Bool {
        let path = "/var/mobile/.sbx_check_3105"
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else { return false }
        close(fd)
        unlink(path)
        return true
    }

    private static func cString(_ pointer: UnsafePointer<CChar>?) -> String {
        guard let pointer = pointer else { return "" }
        return String(cString: pointer)
    }
}
