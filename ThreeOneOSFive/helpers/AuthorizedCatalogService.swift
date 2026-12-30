import Foundation
import Combine

/// Unified catalog owner: WQFiles scan/protocol for identity, VINI UI as presentation.
final class AuthorizedCatalogService: ObservableObject {
    static let shared = AuthorizedCatalogService()

    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isResolving = false
    @Published private(set) var lastError: String?

    private var reloadToken = UUID()
    private(set) var hasLoadedOnce = false

    func ensureLoaded() { if !hasLoadedOnce { refresh(reason: "initial") } }

    func refresh(reason: String = "manual") {
        let requestToken = UUID()
        reloadToken = requestToken
        hasLoadedOnce = true
        // iOS 15+: hotd0g is the route on 15-18 / patched 27.3+; worse_query on 26+.
        // Run discovery/reset/load unconditionally so LS mapping is available on all supported versions.
        wq_enumerate_invalidate()
        wq_display_names_reset_miss()
        _ = wq_discover_ls_store()
        wq_load_display_names()
        WQFilesIdentityResolver.logExperimentalAppGroupStatus()
        log("catalog: reload start reason=\(reason) token=\(requestToken.uuidString) enabled=\(WQFilesIdentityResolver.isEnabled)")
        DispatchQueue.main.async {
            self.isLoading = true
            self.isResolving = true
            self.lastError = nil
        }
        DispatchQueue.global(qos: .userInitiated).async(group: nil, qos: .userInitiated, flags: []) {
            // Provisional MG token path: legacy App Group Caches symlink first,
            // splork/GestaltX race fallback only when the legacy path fails.
            let mgTokenHandle = MGTokenAcquireAndRecord()
            defer {
                if mgTokenHandle >= 0 { MGTokenRelease(mgTokenHandle) }
            }
            let mgTokenDiag = (MGTokenLastDiagnostics() as? [String: Any]) ?? [:]
            let mgTokenMode = (mgTokenDiag["mode"] as? String) ?? "unknown"
            log("catalog: mgtoken handle=\(mgTokenHandle) mode=\(mgTokenMode)")

            // Bounded LaunchServices store discovery before identity resolution
            // (the shared scan is skipped on the hotd0g direct-listing route).
            let lsStoreFound = wq_discover_ls_store()
            wq_load_display_names()
            log("catalog: ls_store found=\(lsStoreFound) names_loaded=\(wq_display_names_loaded())")

            // Native-style inventory: enumerate authorized app-data containers.
            let inventory = ContainerStore.containersFromFilesystem()
            let inventoryPaths = inventory.map(\.containerPath)
            log("catalog: inventory containers=\(inventory.count)")

            // WQFiles protocol identity resolution (same protocol as WQIntegratedIdentities/Hotdog).
            var resolved: [InstalledApp] = []
            var seen = Set<String>()

            if #available(iOS 26.0, *) {
                let ids = WQIntegratedIdentities(inventoryPaths)
                for item in inventory {
                    let canonical = ContainerDiscoveryMerger.canonicalPath(item.containerPath)
                    guard seen.insert(canonical).inserted else { continue }
                    if let fields = ids[item.containerPath] ?? ids[canonical],
                       let bid = fields["bundleID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                       ContainerBundleCandidateResolver.isValidBundleIdentifier(bid), UUID(uuidString: bid) == nil {
                        let name = fields["displayName"] ?? bid
                        resolved.append(InstalledApp(bundleID: bid, name: name, containerPath: canonical, version: "", icon: item.icon))
                        continue
                    }
                    // Direct WQFiles protocol fallback for this container.
                    let label = wq_bundle_id_for_container(canonical) as String?
                    if let bid = label?.trimmingCharacters(in: .whitespacesAndNewlines),
                       ContainerBundleCandidateResolver.isValidBundleIdentifier(bid), UUID(uuidString: bid) == nil {
                        let name = (wq_display_name(bid) as String?) ?? bid
                        resolved.append(InstalledApp(bundleID: bid, name: name, containerPath: canonical, version: "", icon: item.icon))
                        continue
                    }
                    if let metadata = ContainerStore.readContainerMetadata(containerPath: item.containerPath) {
                        let bid = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !bid.isEmpty, UUID(uuidString: bid) == nil {
                            let name = metadata.displayName.isEmpty ? bid : metadata.displayName
                            resolved.append(InstalledApp(bundleID: bid, name: name, containerPath: canonical, version: "", icon: item.icon))
                            continue
                        }
                    }
                }
            } else {
                let identities = WQFilesIdentityResolver.resolve(containerPaths: inventoryPaths)
                resolved = WQFilesIdentityMerge.verifiedApps(identities: identities, originalApps: inventory)
                for item in inventory {
                    let canonical = ContainerDiscoveryMerger.canonicalPath(item.containerPath)
                    if resolved.contains(where: { ContainerDiscoveryMerger.canonicalPath($0.containerPath) == canonical }) { continue }
                    if let metadata = ContainerStore.readContainerMetadata(containerPath: item.containerPath) {
                        let bid = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !bid.isEmpty, UUID(uuidString: bid) == nil {
                            let name = metadata.displayName.isEmpty ? bid : metadata.displayName
                            resolved.append(InstalledApp(bundleID: bid, name: name, containerPath: canonical, version: "", icon: item.icon))
                        }
                    }
                }
            }

            let deduped = AppDataCatalogMerger.merge(identified: resolved, fallback: [], identifier: { $0.bundleID }, path: { $0.containerPath })
            var result = deduped.filter { ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID) }
            result.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            log("catalog: resolved=\(result.count) unresolved=\(max(0, inventory.count - result.count)) token=\(requestToken.uuidString)")

            DispatchQueue.main.async {
                guard self.reloadToken == requestToken else { log("catalog: discarded token=\(requestToken.uuidString)"); return }
                self.apps = result
                self.isLoading = false
                self.isResolving = false
                self.lastError = nil
            }
        }
    }

    func resolveContainerPath(bundleID: String) -> String? {
        if let app = apps.first(where: { $0.bundleID == bundleID }) {
            let path = app.containerPath
            if ContainerStore.isApplicationContainerPath(path) { return path }
        }
        return ContainerStore.resolveAppContainerPath(bundleID: bundleID)
    }
}
