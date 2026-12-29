import SwiftUI
import UIKit
import UniformTypeIdentifiers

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

// MARK: - Provisional Diagnostics (VINI-IPA 78c0a3e integration)
// These fields are populated in onAppear and logged to console only,
// do NOT modify any SwiftUI visual elements or add UI components.
extension PatchProjectsView {
    
    // Diagnostic state stored locally, not displayed in UI unless explicitly added
    @State private var lsStoreDiscovered: Bool = false
    @State private var lsStorePath: String = ""
    @State private var lsContainerPaths: Int = 0
    @State private var displayNamesLoadedBefore: Bool = false
    @State private var displayNamesLoadedAfter: Bool = false
    @State private var tokenMode: MGTokenMode = .unknown
    @State var cachesReadable: Bool = false
    @State var cachesWritable: Bool = false
    @State var error: String = ""
    @State var lines: Int = 0
    
    // Diagnostic functions from WQFiles integration
    private func runProvisionalDiagnostics() {
        // Run bounded LS store discovery (hotd0g direct listing first, then bounded search)
        lsStoreDiscovered = wq_discover_ls_store()
        
        // Load display names after discovery
        wq_load_display_names()
        displayNamesLoadedAfter = wq_display_names_loaded()
        
        // Get container path count from discovered LS store
        lsContainerPaths = wq_ls_container_paths()
        
        // Update token mode and cache status from MGTokenAccess
        _ = MGTokenAcquireAndRecord()
        tokenMode = currentTokenMode
        cachesReadable = cachesReadable  // already set by MGTokenAcquireAndRecord
        cachesWritable = cachesWritable
        
        // Reset miss state for next load cycle
        wq_display_names_reset_miss()
        
        // Log all diagnostic fields to console (no UI impact)
        lines = 1  // header line
        print("(diag) ls_store_discovered=\(lsStoreDiscovered ? "true" : "false")")
        print("(diag) ls_store=\(lsStorePath)")
        print("(diag) ls_container_paths=\(lsContainerPaths)")
        print("(diag) display_names_loaded_before=\(displayNamesLoadedBefore ? "true" : "false")")
        print("(diag) display_names_loaded_after=\(displayNamesLoadedAfter ? "true" : "false")")
        print("(diag) token_mode=\(tokenMode.rawValue)")
        print("(diag) caches_readable=\(cachesReadable)")
        print("(diag) caches_writable=\(cachesWritable)")
        print("(diag) error=\(error)")
        print("(diag) lines=\(lines)")
        
        // Also check hotd0g route status
        print("(diag) hotdog_status=\(wq_hotdog_entitled() ? "entitled" : "not_entitled")")
        print("(diag) access_route=\(currentAccessRoute.rawValue == 1 ? "prefer_hotd0g" : currentAccessRoute.rawValue == 2 ? "worse_query_only" : "auto")")
    }
    
    // Run diagnostics on appear (offline, no UI impact)
    // This executes once when the view appears, similar to VINI-IPA behavior
    .onAppear {
        // Initialize display names loaded before state
        displayNamesLoadedBefore = wq_display_names_loaded()
        
        // Run full provisional diagnostic suite
        runProvisionalDiagnostics()
    }
}
