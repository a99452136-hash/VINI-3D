import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Darwin

private enum PatchPackagePickerPolicy {
    static let packageType = UTType(filenameExtension: "3105") ?? .data
    static let allowedContentTypes: [UTType] = [packageType, .data]
    static let copiesSelectedDocument = true
}

struct PatchProjectsView: View {
    @Environment(\.appLanguage) private var language
    @EnvironmentObject private var draftCoordinator: PatchDraftCoordinator
    @EnvironmentObject private var store: PatchProjectStore
    @State private var showCreate = false
    @State private var showImporter = false
    @State private var searchText = ""
    @State private var selectedIDs = Set<UUID>()
    @State private var isWorking = false

    private var filteredItems: [PatchLibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.items }
        return store.items.filter { item in
            if item.packageURL.lastPathComponent.localizedCaseInsensitiveContains(query) {
                return true
            }
            guard let project = item.project else { return false }
            return project.name.localizedCaseInsensitiveContains(query)
                || project.allBundleIdentifiers.contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
                || project.directories.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                }
                || project.rules.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                        || $0.replacementFilename.localizedCaseInsensitiveContains(query)
                }
        }
    }

    private var selectedItems: [PatchLibraryItem] {
        store.items.filter { selectedIDs.contains($0.id) }
    }

    private enum BatchAction {
        case apply
        case restore
        case mixed
        case none
    }

    private var batchAction: BatchAction {
        let items = selectedItems
        guard !items.isEmpty else { return .none }
        var appliedCount = 0
        for item in items {
            if DevicePatchService.latestReceipt(projectID: item.id) != nil {
                appliedCount += 1
            }
        }
        if appliedCount == 0 { return .apply }
        if appliedCount == items.count { return .restore }
        return .mixed
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AppSearchField(
                    text: $searchText,
                    prompt: language.text("patch.search"),
                    clearLabel: language.text("common.clear")
                )
                Divider()
                List {
                    if store.items.isEmpty && !store.isBusy {
                        emptyState
                            .listRowSeparator(.hidden)
                    } else if filteredItems.isEmpty && !store.isBusy {
                        searchEmptyState
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(filteredItems) { item in
                            itemRow(item)
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { filteredItems[$0].id }
                            ids.forEach { selectedIDs.remove($0) }
                            offsets.map { filteredItems[$0] }.forEach(store.delete)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.pageBackground)

                bottomActionBar
            }
            .navigationTitle(language.text("patch.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showCreate = true
                        } label: {
                            Label(language.text("patch.new"), systemImage: "doc.badge.plus")
                        }
                        Button {
                            showImporter = true
                        } label: {
                            Label(language.text("patch.import"), systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        if store.isBusy || isWorking {
                            ProgressView()
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(store.isBusy || isWorking)
                    .accessibilityLabel(language.text("patch.add"))
                }
            }
            .sheet(isPresented: $showImporter) {
                FileDocumentPicker(
                    allowedContentTypes: PatchPackagePickerPolicy.allowedContentTypes,
                    copiesSelectedDocument: PatchPackagePickerPolicy.copiesSelectedDocument,
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showImporter = false
                        if case .success(let urls) = result, let url = urls.first {
                            store.importPackage(at: url)
                        }
                    },
                    onCancel: {
                        showImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCreate) {
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false
                ) { project, password in
                    store.create(project: project, password: password)
                }
            }
            .sheet(item: $draftCoordinator.request) { request in
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false,
                    initialDraft: request.draft
                ) { project, password in
                    store.create(project: project, password: password)
                    draftCoordinator.clear()
                }
            }
            .sheet(item: $store.passwordRequest, onDismiss: store.cancelUnlock) { _ in
                PatchUnlockView(store: store)
            }
            .alert(item: $store.alert) { alert in
                Alert(
                    title: Text(language.text(alert.titleKey)),
                    message: Text(alert.message(language: language)),
                    dismissButton: .default(Text(language.text("common.ok")))
                )
            }
            .onAppear(perform: consumeExternalImport)
            .onChange(of: draftCoordinator.importRequest?.id) { _ in
                consumeExternalImport()
            }
            .onChange(of: store.items.map(\.id)) { _ in
                let valid = Set(store.items.map(\.id))
                selectedIDs = selectedIDs.intersection(valid)
            }
        }
    }

    private func consumeExternalImport() {
        guard let request = draftCoordinator.importRequest else { return }
        draftCoordinator.clearImport()
        store.importPackage(from: request.source)
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: handlePrimaryAction) {
                HStack(spacing: 10) {
                    if isWorking {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(primaryButtonTitle)
                        .font(.headline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(primaryButtonColor)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .disabled(isWorking || !canRunPrimaryAction)
            .opacity((isWorking || !canRunPrimaryAction) ? 0.55 : 1)
        }
        .background(.ultraThinMaterial)
    }

    private var primaryButtonTitle: String {
        switch batchAction {
        case .restore:
            return language.rawValue.lowercased().hasPrefix("es") ? "Restaurar" : "Restore"
        case .apply, .mixed, .none:
            return language.rawValue.lowercased().hasPrefix("es") ? "Aplicar" : "Apply"
        }
    }

    private var primaryButtonColor: Color {
        switch batchAction {
        case .restore:
            return .red
        case .apply, .mixed, .none:
            return .green
        }
    }

    private var canRunPrimaryAction: Bool {
        switch batchAction {
        case .apply, .restore:
            return !selectedItems.isEmpty
        case .mixed, .none:
            return false
        }
    }

    private func itemRow(_ item: PatchLibraryItem) -> some View {
        let selected = selectedIDs.contains(item.id)
        let isApplied = DevicePatchService.latestReceipt(projectID: item.id) != nil
        return Button {
            if item.project == nil {
                store.requestUnlock(for: item)
            } else {
                if selected { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
            }
        } label: {
            PatchProjectRow(item: item, isApplied: isApplied, selected: selected)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(selected ? Color.green.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(selected ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.badge.plus")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(AppTheme.accent)
            Text(language.text("patch.empty_title"))
                .font(.subheadline.weight(.medium))
            Text(language.text("patch.empty_message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .listRowBackground(Color.clear)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("patch.search_empty"))
                .font(.subheadline.weight(.medium))
            Text(language.text("patch.search_empty_message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .listRowBackground(Color.clear)
    }

    private func handlePrimaryAction() {
        let items = selectedItems
        guard !items.isEmpty, !isWorking else { return }
        switch batchAction {
        case .apply:
            applySelected(items: items)
        case .restore:
            restoreSelected(items: items)
        case .mixed, .none:
            break
        }
    }

    private func applySelected(items: [PatchLibraryItem]) {
        isWorking = true
        Task.detached(priority: .userInitiated) {
            for item in items {
                guard let baseProject = item.project else { continue }
                do {
                    let project = item.summary.schemaVersion >= 2
                        ? try PatchProjectLibrary.synchronizeWorkspace(item: item)
                        : baseProject
                    _ = try DevicePatchService.apply(project: project)
                } catch {
                    // No confirmation message; button state reflects real receipts.
                }
            }
            await MainActor.run {
                store.reload()
                isWorking = false
            }
        }
    }

    private func restoreSelected(items: [PatchLibraryItem]) {
        isWorking = true
        Task.detached(priority: .userInitiated) {
            for item in items {
                guard let receipt = DevicePatchService.latestReceipt(projectID: item.id) else { continue }
                do {
                    try DevicePatchService.restore(receipt: receipt, allowChangedTargets: true)
                } catch {
                    // No confirmation message; button state reflects real receipts.
                }
            }
            await MainActor.run {
                store.reload()
                isWorking = false
            }
        }
    }
}

private struct PatchProjectRow: View {
    @Environment(\.appLanguage) private var language
    let item: PatchLibraryItem
    let isApplied: Bool
    let selected: Bool

    private var statusText: String {
        if language.rawValue.lowercased().hasPrefix("es") {
            return isApplied ? "Aplicado" : "Disponible"
        }
        return isApplied ? "Applied" : "Available"
    }

    var body: some View {
        HStack(spacing: 12) {
            AppRowIcon(systemName: item.isLocked ? "lock.doc.fill" : "shippingbox.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.project?.name ?? language.text("patch.locked_project"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(item.isLocked
                     ? language.text("patch.locked_message")
                     : item.project?.allBundleIdentifiers.joined(separator: ", ") ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if item.project != nil {
                Text(statusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isApplied ? Color.green : Color.secondary)
            } else if selected {
                Color.clear.frame(width: 1, height: 1)
            }
        }
    }
}

private struct PatchUnlockView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: PatchProjectStore
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                SecureField(language.text("patch.password"), text: $password)
                    .textContentType(.password)
                if let errorKey = store.unlockErrorKey {
                    Text(language.text(errorKey))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Section {
                    Text(language.text("patch.password_once_message"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(language.text("patch.unlock"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) { store.cancelUnlock() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("patch.unlock")) { unlock() }
                        .disabled(password.isEmpty)
                }
            }
        }
    }

    private func unlock() {
        store.unlock(password: password)
        password = ""
    }
}

struct AccessDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: PatchProjectStore
    @State private var tokenRows: [String] = []
    @State private var rows: [String] = []
    @State private var isRunning = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Seccion provisional. Muestra si se obtuvo el token concreto de acceso durante el descubrimiento. No cambia el parcheo, la autenticacion ni los permisos de la app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if tokenRows.isEmpty {
                        Text("Pulsa \"Probar descubrimiento\" para ejecutar la comprobacion actual.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(tokenRows.enumerated()), id: \.offset) { _, row in
                            Text(row)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text("Archivos / acceso - Token MG (provisional)")
                }

                Section("Estado WQ / descubrimiento (provisional)") {
                    if rows.isEmpty {
                        Text("Pulsa \"Probar descubrimiento\" para ver el estado actual.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            Text(row)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Diagnostico acceso (provisional)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRunning ? "Probando..." : "Probar descubrimiento") {
                        runProbe()
                    }
                    .disabled(isRunning)
                }
            }
        }
    }

    private func runProbe() {
        isRunning = true
        Task.detached(priority: .userInitiated) {
            var out: [String] = []
            let route = Int(wq_access_route().rawValue)
            let hotdog = (wq_hotdog_status() as String?) ?? "nil"
            let namesBefore = wq_display_names_loaded()
            wq_display_names_reset_miss()
            let lsStoreFound = wq_discover_ls_store()
            wq_load_display_names()
            let namesAfter = wq_display_names_loaded()
            let lsStore = UserDefaults.standard.string(forKey: "WQLaunchServicesStore") ?? "nil"
            let lsContainers = wq_ls_container_paths(nil)?.count ?? 0
            out.append("route=\(route)")
            out.append("hotdog_status=\(hotdog)")
            out.append("ls_store_discovered=\(lsStoreFound ? "true" : "false")")
            out.append("ls_store=\(lsStore)")
            out.append("ls_container_paths=\(lsContainers)")
            out.append("display_names_loaded_before=\(namesBefore ? "true" : "false")")
            out.append("display_names_loaded_after=\(namesAfter ? "true" : "false")")

            let probeTokenHandle = MGTokenAcquireAndRecord()
            let tokenDiagRaw = (MGTokenLastDiagnostics() as? [String: Any]) ?? [:]
            if probeTokenHandle >= 0 { MGTokenRelease(probeTokenHandle) }
            let probeError: String = probeTokenHandle < 0 ? MGTokenDescriptionForError(probeTokenHandle) : ""
            let tokenOut = AccessDiagnosticsSheet.formatTokenDiagnostics(
                tokenDiagRaw,
                probeHandle: probeTokenHandle,
                probeError: probeError
            )

            let bundleIDs = await MainActor.run {
                Array(Set(store.items.compactMap { $0.project?.allBundleIdentifiers }.flatMap { $0 })).sorted()
            }
            if bundleIDs.isEmpty {
                out.append("bundles=(sin proyectos cargados)")
            }
            for bundleID in bundleIDs {
                let path = AuthorizedCatalogService.shared.resolveContainerPath(bundleID: bundleID) ?? "nil"
                out.append("bundle=\(bundleID)")
                out.append("  resolved=\(path)")
                if path != "nil" {
                    var st = stat()
                    let ok = wq_stat(path, &st)
                    let err = errno
                    out.append("  wq_stat=\(ok ? "ok" : "fail") errno=\(err)")
                    if ok {
                        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
                        out.append("  isDir=\(isDir ? "true" : "false")")
                    }
                    let grant = wq_grant(path)
                    out.append("  wq_grant=\(grant ? "ok" : "fail")")
                }
            }
            out.append(contentsOf: KRWAccessProvider.diagnosticsProbe(bundleIDs: bundleIDs))
            await MainActor.run {
                tokenRows = tokenOut
                rows = out
                isRunning = false
            }
        }
    }

    private nonisolated static func formatTokenDiagnostics(
        _ diag: [String: Any],
        probeHandle: Int64,
        probeError: String
    ) -> [String] {
        func text(_ key: String) -> String {
            guard let value = diag[key] else { return "-" }
            if let array = value as? [Any] {
                return array.isEmpty ? "-" : array.map { "\($0)" }.joined(separator: ",")
            }
            if let string = value as? String {
                return string.isEmpty ? "-" : string
            }
            if let number = value as? NSNumber {
                return number.stringValue
            }
            return "\(value)"
        }
        func flag(_ key: String) -> String {
            guard let value = diag[key] else { return "-" }
            if let number = value as? NSNumber { return number.boolValue ? "true" : "false" }
            if let boolean = value as? Bool { return boolean ? "true" : "false" }
            return "\(value)"
        }
        func flagsHex() -> String {
            guard let number = diag["legacyFlags"] as? NSNumber else { return "-" }
            return String(format: "0x%llx", number.uint64Value)
        }

        let handle = (diag["handle"] as? NSNumber)?.int64Value ?? probeHandle
        let achieved = handle >= 0
        let legacyWin = (diag["legacyWin"] as? NSNumber)?.boolValue ?? false
        let raceWin = (diag["raceWin"] as? NSNumber)?.boolValue ?? false

        var lines: [String] = []
        lines.append("token_access=\(achieved ? "OK" : "NO")")
        lines.append("token_handle=\(handle)")
        lines.append("token_mode=\(text("mode"))")
        lines.append("os=\(text("os"))")
        lines.append("legacy_win=\(legacyWin ? "true" : "false")")
        lines.append("legacy_group=\(text("legacyGroup"))")
        lines.append("legacy_flags=\(flagsHex())")
        lines.append("legacy_tail=\(text("legacyTokenTail"))")
        lines.append("race_attempted=\(flag("raceAttempted"))")
        lines.append("race_win=\(raceWin ? "true" : "false")")
        lines.append("race_group=\(text("raceGroup"))")
        lines.append("race_attempts=\(text("raceAttempts"))")
        lines.append("race_delay_us=\(text("raceDelay"))")
        lines.append("parent_handle=\(text("parentHandle"))")
        lines.append("parent_route=\(text("parentRoute"))")
        lines.append("parent_class=\(text("parentTokenClass"))")
        lines.append("parent_error=\(text("parentError"))")
        lines.append("parent_status=\(text("parentStatus"))")
        lines.append("can_race=\(flag("canRace"))")
        lines.append("parent_write=\(text("parentWrite"))")
        lines.append("token_path=\(text("tokenPath"))")
        lines.append("token_tail=\(text("tokenTail"))")
        lines.append("caches_writable=\(flag("cachesWritable"))")
        lines.append("caches_readable=\(flag("cachesReadable"))")
        lines.append("caches_read_error=\(text("cachesReadError"))")
        lines.append("groups=\(text("groups"))")
        lines.append("safe_groups=\(text("safeGroups"))")
        lines.append("protected_groups=\(text("protectedGroups"))")
        lines.append("legacy_groups=\(text("legacyGroups"))")
        lines.append("error=\(text("error"))")
        lines.append("error_code=\(text("errorCode"))")
        if !probeError.isEmpty {
            lines.append("probe_error=\(probeError)")
        }
        lines.append("parent_released=\(flag("parentReleased"))")
        if let all = diag["lines"] as? [Any], !all.isEmpty {
            lines.append("lines=\(all.count)")
            for (index, entry) in all.enumerated() {
                lines.append("  [\(index)] \(entry)")
            }
        } else if let tail = diag["linesTail"] as? [Any], !tail.isEmpty {
            lines.append("lines_tail=\(tail.count)")
            for (index, entry) in tail.enumerated() {
                lines.append("  [\(index)] \(entry)")
            }
        }
        return lines
    }
}
