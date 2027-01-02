import Combine
import CryptoKit
import Dispatch
import Foundation

// Kernel-targeted patch system for app bundles.
// Independent from the userland data-container patch engine: every write goes
// through KRWAccessProvider (Terminus) and targets files inside an installed
// .app bundle resolved through the kernel bundle scan.

struct KernelPatchProject: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var bundleID: String
    var createdAt: Date
    var updatedAt: Date
    var rules: [PatchRule]

    init(
        id: UUID = UUID(),
        name: String,
        bundleID: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        rules: [PatchRule] = []
    ) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.rules = rules
    }
}

struct KernelPatchTargetReceipt: Codable, Hashable {
    let ruleID: UUID
    let bundleID: String
    let relativePath: String
    let targetPath: String
    let originalExisted: Bool
    let backupFilename: String?
    let replacementDigest: String
}

struct KernelPatchReceipt: Codable, Identifiable, Hashable {
    let id: UUID
    let projectID: UUID
    let bundleID: String
    let bundlePath: String
    let appliedAt: Date
    let targets: [KernelPatchTargetReceipt]
}

enum KernelPatchError: Error, LocalizedError {
    case unsupportedBuild
    case kernelInactive
    case invalidProject
    case bundleNotFound(String)
    case targetOutsideBundle(String)
    case invalidPath(String)
    case parentDirectoryMissing(String)
    case targetIsDirectory(String)
    case symlinkTarget(String)
    case readFailed(String, Int32)
    case backupFailed(String)
    case missingPayload(String)
    case writeFailed(String)
    case alreadyApplied
    case notApplied
    case restoreFailed(String)
    case importFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedBuild:
            return "El acceso kernel solo está disponible en iOS 27.0-27.2.1 (builds 24A*/24B*)."
        case .kernelInactive:
            return "Kernel inactivo: activa Terminus antes de aplicar parches."
        case .invalidProject:
            return "Proyecto de parche kernel no válido."
        case .bundleNotFound(let bundleID):
            return "No se encontró el bundle \(bundleID) mediante kernel."
        case .targetOutsideBundle(let path):
            return "Ruta fuera del bundle: \(path)."
        case .invalidPath(let path):
            return "Ruta relativa inválida: \(path)."
        case .parentDirectoryMissing(let path):
            return "La carpeta destino no existe dentro del .app para: \(path). Usa una ruta relativa a la raíz del .app que apunte a un archivo (sin incluir el nombre .app)."
        case .targetIsDirectory(let path):
            return "La ruta apunta a una carpeta, no a un archivo: \(path). Elige un archivo dentro de esa carpeta."
        case .symlinkTarget(let path):
            return "La ruta es un enlace simbólico y no se puede parchear: \(path)."
        case .readFailed(let path, let code):
            return "No se pudo leer \(path) (errno=\(code))."
        case .backupFailed(let detail):
            return "No se pudo crear el respaldo: \(detail)."
        case .missingPayload(let path):
            return "Falta el archivo de reemplazo para \(path). Edita la regla y vuelve a elegir el archivo."
        case .writeFailed(let path):
            return "Escritura kernel falló en \(path)."
        case .alreadyApplied:
            return "El parche ya está aplicado."
        case .notApplied:
            return "El parche no está aplicado."
        case .restoreFailed(let paths):
            return "No se pudo restaurar: \(paths)."
        case .importFailed(let detail):
            return "Importación fallida: \(detail)."
        }
    }
}

enum KernelPatchPaths {
    static func rootURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = base.appendingPathComponent("KernelPatches", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func projectsFileURL() throws -> URL {
        try rootURL().appendingPathComponent("projects.json", isDirectory: false)
    }

    static func receiptsFileURL() throws -> URL {
        try rootURL().appendingPathComponent("receipts.json", isDirectory: false)
    }

    static func backupDirectory(projectID: UUID, receiptID: UUID) throws -> URL {
        let root = try rootURL().appendingPathComponent("Backups", isDirectory: true)
        let dir = root
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
            .appendingPathComponent(receiptID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func payloadsDirectory() throws -> URL {
        let dir = try rootURL().appendingPathComponent("Payloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func payloadURL(for ruleID: UUID) throws -> URL {
        try payloadsDirectory()
            .appendingPathComponent("\(ruleID.uuidString).payload", isDirectory: false)
    }

    static func stagingDirectory() throws -> URL {
        let dir = try rootURL().appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

enum KernelPatchService {
    // MARK: - Persistence

    /// True when projects.json still embeds large replacement payloads inline
    /// (legacy format). Callers can then migrate on a background queue.
    static func hasLegacyLargeStore() -> Bool {
        guard let url = try? KernelPatchPaths.projectsFileURL(),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 8 * 1024 * 1024
    }

    static func loadProjects() -> [KernelPatchProject] {
        guard let url = try? KernelPatchPaths.projectsFileURL(),
              let data = try? Data(contentsOf: url) else {
            return []
        }
        let decodedProjects: [KernelPatchProject]
        do {
            decodedProjects = try JSONDecoder().decode([KernelPatchProject].self, from: data)
        } catch {
            log("[kernel-patch] load projects decode failed bytes=\(data.count): \(error.localizedDescription)")
            return []
        }
        var projects = decodedProjects
        var migrated = false
        for projectIndex in projects.indices {
            for ruleIndex in projects[projectIndex].rules.indices {
                let rule = projects[projectIndex].rules[ruleIndex]
                guard rule.hasReplacement else { continue }
                guard let payloadURL = try? KernelPatchPaths.payloadURL(for: rule.id) else { continue }
                if !rule.replacementData.isEmpty {
                    do {
                        try rule.replacementData.write(to: payloadURL, options: [.atomic])
                        projects[projectIndex].rules[ruleIndex].replacementData = Data()
                        migrated = true
                    } catch {
                        log("[kernel-patch] failed to offload payload rule=\(rule.id.uuidString): \(error.localizedDescription)")
                    }
                }
            }
        }
        if migrated {
            log("[kernel-patch] migrated inline rule payloads to Payloads directory")
            _ = saveProjects(projects)
        }
        return projects.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    static func saveProjects(_ projects: [KernelPatchProject]) -> Bool {
        guard let url = try? KernelPatchPaths.projectsFileURL() else { return false }
        do {
            var referencedRuleIDs = Set<UUID>()
            for project in projects {
                for rule in project.rules {
                    referencedRuleIDs.insert(rule.id)
                    guard rule.hasReplacement else { continue }
                    let payloadURL = try KernelPatchPaths.payloadURL(for: rule.id)
                    let exists = FileManager.default.fileExists(atPath: payloadURL.path)
                    if !rule.replacementData.isEmpty {
                        try rule.replacementData.write(to: payloadURL, options: [.atomic])
                    } else if !exists {
                        // Rule explicitly carries a replacement filename; create
                        // an empty payload only if nothing exists on disk yet.
                        try Data().write(to: payloadURL, options: [.atomic])
                    }
                }
            }
            let lightweight = projects.map { project -> KernelPatchProject in
                var copy = project
                copy.rules = project.rules.map { rule -> PatchRule in
                    var ruleCopy = rule
                    ruleCopy.replacementData = Data()
                    return ruleCopy
                }
                return copy
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let encoded = try encoder.encode(lightweight)
            try encoded.write(to: url, options: [.atomic])
            if let payloadsDir = try? KernelPatchPaths.payloadsDirectory(),
               let files = try? FileManager.default.contentsOfDirectory(
                   at: payloadsDir,
                   includingPropertiesForKeys: nil
               ) {
                for file in files where file.pathExtension == "payload" {
                    guard let uuid = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                    if !referencedRuleIDs.contains(uuid) {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
            return true
        } catch {
            log("[kernel-patch] save projects failed: \(error.localizedDescription)")
            return false
        }
    }

    static func payloadExists(for ruleID: UUID) -> Bool {
        guard let url = try? KernelPatchPaths.payloadURL(for: ruleID) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func payloadSize(for ruleID: UUID) -> Int64? {
        guard let url = try? KernelPatchPaths.payloadURL(for: ruleID),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private static func ensurePayloadURL(for rule: PatchRule) -> URL? {
        guard rule.hasReplacement else { return nil }
        guard let url = try? KernelPatchPaths.payloadURL(for: rule.id) else { return nil }
        let exists = FileManager.default.fileExists(atPath: url.path)
        if !rule.replacementData.isEmpty {
            do {
                try rule.replacementData.write(to: url, options: [.atomic])
            } catch {
                log("[kernel-patch] failed to write payload rule=\(rule.id.uuidString): \(error.localizedDescription)")
                return nil
            }
        } else if !exists {
            return nil
        }
        return url
    }

    private static func fileSizeAndSHA256(at url: URL) -> (size: Int64, digest: String?, error: Int32) {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            var total: Int64 = 0
            while true {
                let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
                total += Int64(chunk.count)
            }
            return (total, hexDigest(hasher.finalize()), 0)
        } catch {
            let code = Int32((error as NSError).code)
            return (0, nil, code == 0 ? EIO : code)
        }
    }

    private static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func loadReceipts() -> [KernelPatchReceipt] {
        guard let url = try? KernelPatchPaths.receiptsFileURL(),
              let data = try? Data(contentsOf: url),
              let receipts = try? JSONDecoder().decode([KernelPatchReceipt].self, from: data)
        else { return [] }
        return receipts
    }

    @discardableResult
    static func saveReceipts(_ receipts: [KernelPatchReceipt]) -> Bool {
        guard let url = try? KernelPatchPaths.receiptsFileURL() else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(receipts).write(to: url, options: [.atomic])
            return true
        } catch {
            log("[kernel-patch] save receipts failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Import (.3105)

    static func importProjects(fromPackageData data: Data) throws -> [KernelPatchProject] {
        let summary = try PatchPackageCodec.inspect(data)
        let decoded: DecodedPatchPackage
        let storedKey: Data?
        do {
            storedKey = try PatchKeyStore.load(for: summary)
        } catch {
            storedKey = nil
        }
        if let contentKey = storedKey {
            decoded = try PatchPackageCodec.decode(data, contentKey: contentKey)
        } else if summary.isPasswordProtected {
            throw KernelPatchError.importFailed("El paquete está protegido con contraseña y no hay clave guardada")
        } else {
            decoded = try PatchPackageCodec.decode(data, password: nil)
        }
        let source = decoded.project
        var imported: [KernelPatchProject] = []
        for bundleID in source.allBundleIdentifiers {
            guard (try? PatchPathValidator.canonicalBundleIdentifier(bundleID)) == bundleID else { continue }
            let rules = source.rules.filter { $0.bundleID == bundleID }
            guard !rules.isEmpty else { continue }
            let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            imported.append(KernelPatchProject(
                id: UUID(),
                name: name.isEmpty ? bundleID : name,
                bundleID: bundleID,
                createdAt: Date(),
                updatedAt: Date(),
                rules: rules
            ))
        }
        guard !imported.isEmpty else {
            throw KernelPatchError.importFailed("El paquete no contiene reglas aplicables a un bundle")
        }
        return imported
    }

    // MARK: - Apply / Restore

    static func apply(project: KernelPatchProject) -> Result<KernelPatchReceipt, KernelPatchError> {
        guard KRWAccessProvider.isSupported else { return .failure(.unsupportedBuild) }
        guard KRWAccessProvider.isKernelActive else { return .failure(.kernelInactive) }
        guard !project.rules.isEmpty else { return .failure(.invalidProject) }
        guard !loadReceipts().contains(where: { $0.projectID == project.id }) else {
            return .failure(.alreadyApplied)
        }
        let bundleID: String
        do {
            bundleID = try PatchPathValidator.canonicalBundleIdentifier(project.bundleID)
            guard bundleID == project.bundleID else { return .failure(.invalidProject) }
        } catch {
            return .failure(.invalidProject)
        }

        let resolved = KRWAccessProvider.resolveBundlePathWithKernel(bundleID: bundleID, allowKernelRun: false)
        guard let rawAppPath = resolved.path else {
            if resolved.error == EACCES { return .failure(.kernelInactive) }
            if resolved.error == ENOENT { return .failure(.bundleNotFound(bundleID)) }
            return .failure(.bundleNotFound(bundleID))
        }
        let appPath = ContainerDiscoveryMerger.canonicalPath(rawAppPath)
        guard appPath.hasPrefix("/private/var/containers/Bundle/Application/"),
              appPath.hasSuffix(".app") else {
            return .failure(.targetOutsideBundle(appPath))
        }

        struct ResolvedRule {
            let rule: PatchRule
            let relativePath: String
            let targetPath: String
        }

        var resolvedRules: [ResolvedRule] = []
        var seenTargets = Set<String>()
        for rule in project.rules {
            guard rule.bundleID == bundleID, rule.hasReplacement else {
                return .failure(.invalidProject)
            }
            guard let relativePath = normalizedRelativePath(rule.relativePath, appPath: appPath) else {
                return .failure(.invalidPath(rule.relativePath))
            }
            if relativePath != rule.relativePath {
                log("[kernel-patch] normalized relative path '\(rule.relativePath)' -> '\(relativePath)' bundle=\(bundleID)")
            }
            let target = ContainerDiscoveryMerger.canonicalPath(
                (appPath as NSString).appendingPathComponent(relativePath)
            )
            guard target.hasPrefix(appPath + "/") else {
                return .failure(.targetOutsideBundle(relativePath))
            }
            guard seenTargets.insert(target).inserted else {
                return .failure(.invalidProject)
            }
            resolvedRules.append(ResolvedRule(rule: rule, relativePath: relativePath, targetPath: target))
        }
        log("[kernel-patch] apply start project=\(project.id.uuidString) bundle=\(bundleID) rules=\(resolvedRules.count) bundle_path=\(appPath)")

        struct PreparedRule {
            let rule: PatchRule
            let relativePath: String
            let targetPath: String
            let originalExisted: Bool
            let backupFilename: String?
            let payloadURL: URL
            let payloadSize: Int64
            let payloadDigest: String
        }

        let receiptID = UUID()
        let backupDir: URL
        do {
            backupDir = try KernelPatchPaths.backupDirectory(projectID: project.id, receiptID: receiptID)
        } catch {
            return .failure(.backupFailed(error.localizedDescription))
        }

        var prepared: [PreparedRule] = []
        for resolvedRule in resolvedRules {
            let parentPath = (resolvedRule.targetPath as NSString).deletingLastPathComponent
            let parentInfo = KRWAccessProvider.bundlePathInfo(path: parentPath, allowKernelRun: false)
            guard parentInfo.exists, parentInfo.isDirectory, !parentInfo.isSymbolicLink else {
                try? FileManager.default.removeItem(at: backupDir)
                log("[kernel-patch] precheck failed target=\(resolvedRule.targetPath) parent=\(parentPath) exists=\(parentInfo.exists) is_dir=\(parentInfo.isDirectory) is_link=\(parentInfo.isSymbolicLink) errno=\(parentInfo.error)")
                if parentInfo.exists && parentInfo.isSymbolicLink {
                    return .failure(.symlinkTarget(resolvedRule.relativePath))
                }
                return .failure(.parentDirectoryMissing(resolvedRule.relativePath))
            }
            let targetInfo = KRWAccessProvider.bundlePathInfo(path: resolvedRule.targetPath, allowKernelRun: false)
            if targetInfo.exists {
                if targetInfo.isSymbolicLink {
                    try? FileManager.default.removeItem(at: backupDir)
                    log("[kernel-patch] precheck target is symlink path=\(resolvedRule.targetPath)")
                    return .failure(.symlinkTarget(resolvedRule.relativePath))
                }
                if targetInfo.isDirectory {
                    try? FileManager.default.removeItem(at: backupDir)
                    log("[kernel-patch] precheck target is directory path=\(resolvedRule.targetPath)")
                    return .failure(.targetIsDirectory(resolvedRule.relativePath))
                }
            }
            guard let payloadURL = ensurePayloadURL(for: resolvedRule.rule) else {
                try? FileManager.default.removeItem(at: backupDir)
                log("[kernel-patch] missing payload rule=\(resolvedRule.rule.id.uuidString) relative=\(resolvedRule.relativePath)")
                return .failure(.missingPayload(resolvedRule.relativePath))
            }
            let payloadInfo = fileSizeAndSHA256(at: payloadURL)
            guard payloadInfo.error == 0, let payloadDigest = payloadInfo.digest else {
                try? FileManager.default.removeItem(at: backupDir)
                log("[kernel-patch] payload read failed rule=\(resolvedRule.rule.id.uuidString) relative=\(resolvedRule.relativePath) errno=\(payloadInfo.error)")
                return .failure(.backupFailed("no se pudo leer el archivo de reemplazo de \(resolvedRule.relativePath)"))
            }
            log("[kernel-patch] applying rule=\(resolvedRule.rule.id.uuidString) bundle=\(bundleID) relative=\(resolvedRule.relativePath) target=\(resolvedRule.targetPath) exists=\(targetInfo.exists) bytes=\(payloadInfo.size)")

            if targetInfo.exists {
                let backupFilename = "\(resolvedRule.rule.id.uuidString).original"
                let backupURL = backupDir.appendingPathComponent(backupFilename)
                let copy = KRWAccessProvider.copyBundleFileToLocal(
                    path: resolvedRule.targetPath,
                    localURL: backupURL,
                    allowKernelRun: false
                )
                guard copy.error == 0 else {
                    try? FileManager.default.removeItem(at: backupDir)
                    log("[kernel-patch] backup failed rule=\(resolvedRule.rule.id.uuidString) relative=\(resolvedRule.relativePath) errno=\(copy.error) bytes=\(copy.bytes)")
                    return .failure(.backupFailed("\(resolvedRule.relativePath) errno=\(copy.error)"))
                }
                log("[kernel-patch] backup ok rule=\(resolvedRule.rule.id.uuidString) relative=\(resolvedRule.relativePath) bytes=\(copy.bytes)")
                prepared.append(PreparedRule(
                    rule: resolvedRule.rule,
                    relativePath: resolvedRule.relativePath,
                    targetPath: resolvedRule.targetPath,
                    originalExisted: true,
                    backupFilename: backupFilename,
                    payloadURL: payloadURL,
                    payloadSize: payloadInfo.size,
                    payloadDigest: payloadDigest
                ))
            } else {
                prepared.append(PreparedRule(
                    rule: resolvedRule.rule,
                    relativePath: resolvedRule.relativePath,
                    targetPath: resolvedRule.targetPath,
                    originalExisted: false,
                    backupFilename: nil,
                    payloadURL: payloadURL,
                    payloadSize: payloadInfo.size,
                    payloadDigest: payloadDigest
                ))
            }
        }

        func rollback(_ written: [PreparedRule]) {
            for item in written.reversed() {
                if item.originalExisted, let backupFilename = item.backupFilename {
                    let backupURL = backupDir.appendingPathComponent(backupFilename)
                    if !KRWAccessProvider.tryWritePatchFromFile(path: item.targetPath, sourceFileURL: backupURL) {
                        log("[kernel-patch] rollback restore failed rule=\(item.rule.id.uuidString) relative=\(item.relativePath)")
                    }
                } else {
                    _ = KRWAccessProvider.tryDeleteBundleFile(path: item.targetPath)
                }
            }
            try? FileManager.default.removeItem(at: backupDir)
        }

        var written: [PreparedRule] = []
        var targets: [KernelPatchTargetReceipt] = []
        for item in prepared {
            let wrote = KRWAccessProvider.tryWritePatchFromFile(
                path: item.targetPath,
                sourceFileURL: item.payloadURL
            )
            guard wrote else {
                rollback(written + [item])
                log("[kernel-patch] write failed rule=\(item.rule.id.uuidString) relative=\(item.relativePath) target=\(item.targetPath)")
                return .failure(.writeFailed(item.relativePath))
            }
            let verify = KRWAccessProvider.digestBundleFile(
                path: item.targetPath,
                allowKernelRun: false
            )
            let verified = verify.error == 0
                && verify.size == item.payloadSize
                && verify.digest == item.payloadDigest
            guard verified else {
                // Include this rule in the rollback set before restoring it.
                rollback(written + [item])
                log("[kernel-patch] verify failed rule=\(item.rule.id.uuidString) relative=\(item.relativePath) errno=\(verify.error) size=\(verify.size) expected=\(item.payloadSize) digest=\(verify.digest ?? "nil") expected_digest=\(item.payloadDigest)")
                return .failure(.writeFailed(item.relativePath))
            }
            log("[kernel-patch] verified rule=\(item.rule.id.uuidString) relative=\(item.relativePath) bytes=\(verify.size)")
            written.append(item)
            targets.append(KernelPatchTargetReceipt(
                ruleID: item.rule.id,
                bundleID: bundleID,
                relativePath: item.relativePath,
                targetPath: item.targetPath,
                originalExisted: item.originalExisted,
                backupFilename: item.backupFilename,
                replacementDigest: item.payloadDigest
            ))
        }

        let receipt = KernelPatchReceipt(
            id: receiptID,
            projectID: project.id,
            bundleID: bundleID,
            bundlePath: appPath,
            appliedAt: Date(),
            targets: targets
        )
        var receipts = loadReceipts()
        receipts.removeAll { $0.projectID == project.id }
        receipts.append(receipt)
        guard saveReceipts(receipts) else {
            rollback(written)
            return .failure(.backupFailed("no se pudo guardar el recibo"))
        }
        log("[kernel-patch] applied project=\(project.id.uuidString) bundle=\(bundleID) rules=\(targets.count) bundle_path=\(appPath)")
        return .success(receipt)
    }

    static func restore(receipt: KernelPatchReceipt) -> Result<Void, KernelPatchError> {
        guard KRWAccessProvider.isSupported else { return .failure(.unsupportedBuild) }
        guard KRWAccessProvider.isKernelActive else { return .failure(.kernelInactive) }
        guard let backupDir = try? KernelPatchPaths.backupDirectory(
            projectID: receipt.projectID,
            receiptID: receipt.id
        ) else {
            return .failure(.restoreFailed("sin carpeta de respaldo"))
        }

        // Resolve the live bundle path so restore still works if the app moved
        // to a new container after an update.
        let liveBundlePath: String
        let resolved = KRWAccessProvider.resolveBundlePathWithKernel(
            bundleID: receipt.bundleID,
            allowKernelRun: false
        )
        if let path = resolved.path {
            liveBundlePath = ContainerDiscoveryMerger.canonicalPath(path)
        } else {
            liveBundlePath = receipt.bundlePath
        }

        var failed: [String] = []
        for target in receipt.targets {
            let targetPath = ContainerDiscoveryMerger.canonicalPath(
                (liveBundlePath as NSString).appendingPathComponent(target.relativePath)
            )
            guard targetPath.hasPrefix(liveBundlePath + "/") else {
                failed.append(target.relativePath)
                continue
            }
            if target.originalExisted {
                guard let backupFilename = target.backupFilename else {
                    failed.append(target.relativePath)
                    continue
                }
                let backupURL = backupDir.appendingPathComponent(backupFilename)
                let backupInfo = fileSizeAndSHA256(at: backupURL)
                guard backupInfo.error == 0, let backupDigest = backupInfo.digest else {
                    failed.append(target.relativePath)
                    continue
                }
                if !KRWAccessProvider.tryWritePatchFromFile(path: targetPath, sourceFileURL: backupURL) {
                    log("[kernel-patch] restore write failed relative=\(target.relativePath) target=\(targetPath)")
                    failed.append(target.relativePath)
                    continue
                }
                let verify = KRWAccessProvider.digestBundleFile(
                    path: targetPath,
                    allowKernelRun: false
                )
                if verify.error != 0 || verify.size != backupInfo.size || verify.digest != backupDigest {
                    log("[kernel-patch] restore verify failed relative=\(target.relativePath) errno=\(verify.error) size=\(verify.size) expected=\(backupInfo.size)")
                    failed.append(target.relativePath)
                }
            } else {
                if !KRWAccessProvider.tryDeleteBundleFile(path: targetPath) {
                    failed.append(target.relativePath)
                }
            }
        }
        guard failed.isEmpty else {
            return .failure(.restoreFailed(failed.joined(separator: ", ")))
        }
        var receipts = loadReceipts()
        receipts.removeAll { $0.id == receipt.id }
        _ = saveReceipts(receipts)
        try? FileManager.default.removeItem(at: backupDir)
        log("[kernel-patch] restored receipt=\(receipt.id.uuidString) bundle=\(receipt.bundleID) targets=\(receipt.targets.count)")
        return .success(())
    }

    /// Normalizes a manually-entered path in the editor by stripping a leading
    /// "<AppName>.app/" component if present. The live-bundle normalization in
    /// `normalizedRelativePath(_:appPath:)` still runs at apply time.
    static func normalizedRelativePathForEditing(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("./") {
            value.removeFirst(2)
        }
        var components = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        while components.count >= 2,
              let first = components.first,
              first.lowercased().hasSuffix(".app") {
            components.removeFirst()
        }
        value = components.joined(separator: "/")
        guard let canonical = try? PatchPathValidator.canonicalRelativePath(value),
              canonical == value else {
            return nil
        }
        return canonical
    }

    /// Normalizes a rule's relative path for the live .app bundle:
    /// accepts paths copied from the bundle browser (absolute or starting
    /// with the app folder name like "FreeFire.app/Data/...") and returns a
    /// canonical path relative to the .app root.
    static func normalizedRelativePath(_ raw: String, appPath: String) -> String? {
        let canonicalApp = ContainerDiscoveryMerger.canonicalPath(appPath)
        let appFolderName = (canonicalApp as NSString).lastPathComponent
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("./") {
            value.removeFirst(2)
        }
        if value.hasPrefix(canonicalApp + "/") {
            value = String(value.dropFirst(canonicalApp.count + 1))
        } else if value.hasPrefix("/") {
            let marker = "/" + appFolderName + "/"
            if let range = value.range(of: marker) {
                value = String(value[range.upperBound...])
            }
        }
        var components = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        while components.count >= 2, components.first == appFolderName {
            components.removeFirst()
        }
        value = components.joined(separator: "/")
        guard let canonical = try? PatchPathValidator.canonicalRelativePath(value),
              canonical == value else {
            return nil
        }
        return canonical
    }

}

final class KernelPatchStore: ObservableObject {
    @Published private(set) var projects: [KernelPatchProject] = []
    @Published private(set) var receipts: [KernelPatchReceipt] = []
    @Published private(set) var isBusy = false
    @Published private(set) var isLoading = false

    init() {
        reload()
    }

    func reload() {
        guard !isLoading else { return }
        if KernelPatchService.hasLegacyLargeStore() {
            isLoading = true
            log("[kernel-patch] migrating large legacy project store in background")
            DispatchQueue.global(qos: .userInitiated).async {
                let loadedProjects = KernelPatchService.loadProjects()
                let loadedReceipts = KernelPatchService.loadReceipts()
                DispatchQueue.main.async {
                    self.projects = loadedProjects
                    self.receipts = loadedReceipts
                    self.isLoading = false
                    log("[kernel-patch] legacy store migration finished projects=\(loadedProjects.count) receipts=\(loadedReceipts.count)")
                }
            }
        } else {
            projects = KernelPatchService.loadProjects()
            receipts = KernelPatchService.loadReceipts()
        }
    }

    func latestReceipt(projectID: UUID) -> KernelPatchReceipt? {
        receipts.first { $0.projectID == projectID }
    }

    func isApplied(projectID: UUID) -> Bool {
        latestReceipt(projectID: projectID) != nil
    }

    func upsert(project: KernelPatchProject) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            projects.append(project)
        }
        projects.sort { $0.updatedAt > $1.updatedAt }
        _ = KernelPatchService.saveProjects(projects)
    }

    func delete(project: KernelPatchProject) {
        guard !isApplied(projectID: project.id) else { return }
        projects.removeAll { $0.id == project.id }
        _ = KernelPatchService.saveProjects(projects)
    }

    func apply(
        project: KernelPatchProject,
        completion: @escaping (Result<KernelPatchReceipt, KernelPatchError>) -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KernelPatchService.apply(project: project)
            DispatchQueue.main.async {
                self.isBusy = false
                if case .success(let receipt) = result {
                    self.receipts.removeAll { $0.projectID == project.id }
                    self.receipts.append(receipt)
                    _ = KernelPatchService.saveReceipts(self.receipts)
                }
                completion(result)
            }
        }
    }

    func restore(
        project: KernelPatchProject,
        completion: @escaping (Result<Void, KernelPatchError>) -> Void
    ) {
        guard !isBusy else { return }
        guard let receipt = latestReceipt(projectID: project.id) else {
            completion(.failure(.notApplied))
            return
        }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KernelPatchService.restore(receipt: receipt)
            DispatchQueue.main.async {
                self.isBusy = false
                if case .success = result {
                    self.receipts.removeAll { $0.id == receipt.id }
                    _ = KernelPatchService.saveReceipts(self.receipts)
                }
                completion(result)
            }
        }
    }
}
