import Foundation

struct PatchStoreAlert: Identifiable {
    let id = UUID()
    let titleKey: String
    let messageKey: String
    var messageArgument: String?

    init(titleKey: String, messageKey: String, messageArgument: String? = nil) {
        self.titleKey = titleKey
        self.messageKey = messageKey
        self.messageArgument = messageArgument
    }

    func message(language: AppLanguage) -> String {
        if let messageArgument {
            return language.text(messageKey, messageArgument)
        }
        return language.text(messageKey)
    }
}

@MainActor
final class PatchProjectStore: ObservableObject {
    @Published private(set) var items: [PatchLibraryItem] = []
    @Published private(set) var isBusy = false
    @Published var passwordRequest: PatchPasswordRequest?
    @Published var alert: PatchStoreAlert?
    @Published var unlockErrorKey: String?

    private struct PendingUnlock {
        let data: Data
        let summary: PatchPackageSummary
        let existingURL: URL?
    }

    private var pendingUnlock: PendingUnlock?

    init() {
        NotificationCenter.default.addObserver(
            forName: .patchesDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Copiar patches descargados antes de recargar la UI
                await self?.copyDownloadedPatchesToLibrary(allowOrphanCleanup: false)
                self?.reload()
            }
        }

        log("patch: store initialized, waiting for remote patches")
    }

    // Cargar patches asignados desde el Worker
    func loadAssignedPatches() async {
        logWQEngineStatus(context: "patch-sync")
        do {
            let remotePatches = try await fetchRemotePatchesWithReauth()
            log("remote: worker returned \(remotePatches.count) assigned patches")
            await copyDownloadedPatchesToLibrary(allowOrphanCleanup: true)
            reload()
        } catch let error as RemotePatchError {
            if case .unauthorized = error {
                log("remote: unauthorized after reauth attempt; respecting server authority")
                await clearRemotePatchesFromLibrary()
                await MainActor.run { reload() }
            } else {
                log("remote: failed to load assigned patches - \(error.localizedDescription)")
                await copyDownloadedPatchesToLibrary(allowOrphanCleanup: false)
                await MainActor.run { reload() }
            }
        } catch {
            log("remote: failed to load assigned patches - \(error.localizedDescription)")
            await copyDownloadedPatchesToLibrary(allowOrphanCleanup: false)
            await MainActor.run { reload() }
        }
    }

    private func fetchRemotePatchesWithReauth() async throws -> [RemotePatchInfo] {
        do {
            return try await RemotePatchService.shared.fetchAvailablePatches()
        } catch let error as RemotePatchError {
            guard case .unauthorized = error else { throw error }
            let refreshed = await Self.trySilentRelogin()
            guard refreshed else { throw error }
            return try await RemotePatchService.shared.fetchAvailablePatches()
        }
    }

    private static func trySilentRelogin() async -> Bool {
        await withCheckedContinuation { continuation in
            LoginManager.tryAutoLogin { success, _, _ in
                continuation.resume(returning: success)
            }
        }
    }

    private func clearRemotePatchesFromLibrary() async {
        guard let libraryRoot = try? PatchProjectLibrary.packageRootURL(),
              let existingFiles = try? FileManager.default.contentsOfDirectory(
                at: libraryRoot,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else { return }
        for file in existingFiles where file.pathExtension.lowercased() == "3105" {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("patch-") else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Bridge: RemotePatches â†’ PatchProjects
    // Copia los archivos .3105 descargados por PatchManager/PatchStorage
    // al directorio que escanea PatchProjectLibrary.load().
    // TambiÃ©n elimina de PatchProjects/ los patches remotos que ya no estÃ¡n asignados.
    private func logWQEngineStatus(context: String) {
        let status = (wq_hotdog_status() as String?) ?? "nil"
        let wqText = (wq_log_text() as String?) ?? ""
        let engineLine = wqText.components(separatedBy: "\n").reversed().first(where: { line in
            let l = line.lowercased()
            return l.contains("hotdog:") || l.contains("worse_query") || l.contains("prefer hotd0g") || l.contains("access route")
        }) ?? "none"
        log("patch: wq engine context=\(context) hotdog_status=\(status) last=\(engineLine)")
    }

    private func copyDownloadedPatchesToLibrary(allowOrphanCleanup: Bool) async {
        let patchManager = PatchManager.shared
        let localIds = patchManager.localPatchIds()

        guard let libraryRoot = try? PatchProjectLibrary.packageRootURL() else {
            log("patch: failed to resolve PatchProjects directory")
            return
        }

        // 1. Copiar patches que sÃ­ estÃ¡n asignados
        var copied = 0
        for patchId in localIds {
            guard let data = patchManager.patchData(patchId) else { continue }
            let destURL = libraryRoot.appendingPathComponent("patch-\(patchId).3105")

            // Solo escribir si el contenido cambiÃ³
            if let existingData = try? Data(contentsOf: destURL), existingData == data {
                continue
            }

            do {
                try data.write(to: destURL, options: [.atomic, .completeFileProtection])
                copied += 1
            } catch {
                log("patch: failed to bridge patch \(patchId) â€” \(error.localizedDescription)")
            }
        }
        if copied > 0 {
            log("patch: bridged \(copied) patches to PatchProjects directory")
        }

        // 2. Eliminar de PatchProjects/ los patches remotos que ya no estÃ¡n asignados
        //    Solo eliminamos archivos con formato "patch-<uuid>.3105" (patches remotos)
        //    No tocamos patches creados/importados localmente por el usuario
        guard allowOrphanCleanup else {
            log("patch: skipped orphan cleanup (sync not authoritative)")
            return
        }
        guard let existingFiles = try? FileManager.default.contentsOfDirectory(
            at: libraryRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        let remotePatchIds = Set(localIds)
        var removed = 0

        for file in existingFiles where file.pathExtension.lowercased() == "3105" {
            let name = file.deletingPathExtension().lastPathComponent
            // Solo procesar archivos con formato "patch-<id>"
            guard name.hasPrefix("patch-") else { continue }

            let patchId = String(name.dropFirst("patch-".count))

            // Si este patch remoto ya no estÃ¡ en RemotePatches, eliminarlo
            if !remotePatchIds.contains(patchId) {
                do {
                    try FileManager.default.removeItem(at: file)
                    removed += 1
                    log("patch: removed orphaned remote patch: \(patchId)")
                } catch {
                    log("patch: failed to remove orphaned patch \(patchId) â€” \(error.localizedDescription)")
                }
            }
        }

        if removed > 0 {
            log("patch: removed \(removed) orphaned remote patches from PatchProjects")
        }

        if localIds.isEmpty && removed == 0 {
            log("patch: no downloaded patches to bridge")
        }
    }

    // Recargar todos los patches del directorio
    func reload() {
        items = PatchProjectLibrary.load()
        log("patch: reloaded \(items.count) items from disk")
    }

    func create(project: PatchProject, password: String?) {
        runOperation(successMessageKey: "patch.created_message") {
            let encoded = try PatchPackageCodec.encodeNew(project: project, password: password)
            let summary = try PatchPackageCodec.inspect(encoded.data)
            let workspace = try PatchWorkspaceService.createWorkspace(for: project)
            do {
                if summary.isPasswordProtected {
                    try PatchKeyStore.store(encoded.contentKey, for: summary)
                }
                _ = try PatchProjectLibrary.save(data: encoded.data, projectName: project.name)
            } catch {
                try? FileManager.default.removeItem(at: workspace)
                try? PatchKeyStore.delete(for: summary)
                throw error
            }
        }
    }

    func update(project: PatchProject) {
        guard let item = items.first(where: { $0.id == project.id }),
              let contentKey = item.contentKey else {
            present(.invalidProject)
            return
        }
        runOperation(successMessageKey: "patch.updated_message") {
            let original = try PatchProjectLibrary.readPackage(at: item.packageURL)
            let updated = try PatchPackageCodec.update(
                original,
                project: project,
                contentKey: contentKey
            )
            _ = try PatchProjectLibrary.save(
                data: updated,
                projectName: project.name,
                existingURL: item.packageURL
            )
        }
    }

    func importPackage(at sourceURL: URL) {
        guard !isBusy else { return }
        isBusy = true
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if hasAccess { sourceURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try PatchProjectLibrary.readPackage(at: sourceURL)
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try await Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    await self?.finishOperation(successMessageKey: "patch.imported_message")
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.unsupportedFormat)
            }
        }
    }

    func importPackage(from source: PatchImportSource) {
        switch source {
        case .file(let url):
            importPackage(at: url)
        case .remote(let url):
            importPackage(fromRemoteURL: url)
        case .invalid:
            present(.invalidImportLink)
        }
    }

    private func importPackage(fromRemoteURL remoteURL: URL) {
        guard !isBusy,
              PatchImportRoute.validatedRemoteURL(remoteURL) != nil else {
            if !isBusy { present(.invalidImportLink) }
            return
        }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 60
                configuration.timeoutIntervalForResource = 600
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }

                let (temporaryURL, response) = try await session.download(from: remoteURL)
                defer { try? FileManager.default.removeItem(at: temporaryURL) }
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode),
                      let finalURL = response.url,
                      PatchImportRoute.validatedRemoteURL(finalURL) != nil else {
                    throw PatchPackageError.remoteImportFailed
                }

                let data = try PatchProjectLibrary.readPackage(at: temporaryURL)
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try await Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    await self?.finishOperation(successMessageKey: "patch.imported_message")
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.remoteImportFailed)
            }
        }
    }

    func requestUnlock(for item: PatchLibraryItem) {
        guard item.isLocked, !isBusy else { return }
        do {
            let data = try PatchProjectLibrary.readPackage(at: item.packageURL)
            pendingUnlock = PendingUnlock(data: data, summary: item.summary, existingURL: item.packageURL)
            passwordRequest = PatchPasswordRequest(summary: item.summary)
        } catch let error as PatchPackageError {
            present(error)
        } catch {
            present(.unsupportedFormat)
        }
    }

    func unlock(password: String) {
        guard let pending = pendingUnlock, !isBusy else { return }
        isBusy = true
        unlockErrorKey = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let decoded = try PatchPackageCodec.decode(pending.data, password: password)
                try PatchKeyStore.store(decoded.contentKey, for: pending.summary)
                do {
                    try PatchProjectLibrary.installImportedPackage(
                        data: pending.data,
                        decoded: decoded,
                        summary: pending.summary,
                        existingURL: pending.existingURL
                    )
                } catch {
                    try? PatchKeyStore.delete(for: pending.summary)
                    throw error
                }
                await self?.clearPendingUnlock()
                await self?.finishOperation(successMessageKey: "patch.unlocked_message")
            } catch let error as PatchPackageError {
                await self?.failUnlock(error)
            } catch {
                await self?.failUnlock(.invalidPasswordOrCorruptedPackage)
            }
        }
    }

    func cancelUnlock() {
        clearPendingUnlock()
        isBusy = false
    }

    func clearUnlockError() {
        unlockErrorKey = nil
    }

    func delete(_ item: PatchLibraryItem) {
        do {
            try PatchProjectLibrary.delete(item)
            reload()
        } catch {
            present(.invalidProject)
        }
    }

    func synchronizeWorkspace(projectID: UUID, reportsSuccess: Bool = false) {
        guard let item = items.first(where: { $0.id == projectID }),
              item.summary.schemaVersion >= 2,
              !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                _ = try PatchProjectLibrary.synchronizeWorkspace(item: item)
                await self?.finishWorkspaceSynchronization(reportsSuccess: reportsSuccess)
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func finishWorkspaceSynchronization(reportsSuccess: Bool) {
        reload()
        isBusy = false
        if reportsSuccess {
            alert = PatchStoreAlert(
                titleKey: "common.done",
                messageKey: "patch.workspace_synced_message"
            )
        }
    }

    private func runOperation(
        successMessageKey: String,
        operation: @escaping () throws -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try operation()
                await self?.finishOperation(successMessageKey: successMessageKey)
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func requestPassword(pending: PendingUnlock) {
        pendingUnlock = pending
        passwordRequest = PatchPasswordRequest(summary: pending.summary)
        isBusy = false
    }

    private func existingPackageURL(for packageID: UUID) -> URL? {
        items.first(where: { $0.id == packageID })?.packageURL
    }

    private nonisolated static func persistImportedPackage(
        data: Data,
        summary: PatchPackageSummary,
        existingURL: URL?
    ) throws -> PendingUnlock? {
        if let key = try PatchKeyStore.load(for: summary) {
            let decoded = try PatchPackageCodec.decode(data, contentKey: key)
            try PatchProjectLibrary.installImportedPackage(
                data: data,
                decoded: decoded,
                summary: summary,
                existingURL: existingURL
            )
            return nil
        }
        if summary.isPasswordProtected {
            return PendingUnlock(data: data, summary: summary, existingURL: existingURL)
        }
        let decoded = try PatchPackageCodec.decode(data, password: nil)
        try PatchProjectLibrary.installImportedPackage(
            data: data,
            decoded: decoded,
            summary: summary,
            existingURL: existingURL
        )
        return nil
    }

    private func clearPendingUnlock() {
        pendingUnlock = nil
        passwordRequest = nil
        unlockErrorKey = nil
    }

    private func finishOperation(successMessageKey: String) {
        reload()
        isBusy = false
        alert = PatchStoreAlert(titleKey: "common.done", messageKey: successMessageKey)
    }

    private func failOperation(_ error: PatchPackageError) {
        isBusy = false
        present(error)
    }

    private func failUnlock(_ error: PatchPackageError) {
        isBusy = false
        if case .invalidPasswordOrCorruptedPackage = error {
            unlockErrorKey = "patch.error.wrong_password"
        } else {
            unlockErrorKey = error.localizationKey
        }
    }

    private func present(_ error: PatchPackageError) {
        alert = PatchStoreAlert(
            titleKey: "common.failed",
            messageKey: error.localizationKey,
            messageArgument: error.localizationArgument
        )
    }
}
