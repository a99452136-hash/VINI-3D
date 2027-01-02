import SwiftUI
import UniformTypeIdentifiers

/// Kernel tab: patch system that writes files inside installed app bundles
/// through Terminus (KRWAccessProvider). Fully isolated from the userland
/// data-container patch engine.
struct KernelPatchesView: View {
    @StateObject private var store = KernelPatchStore()
    @State private var supported = false
    @State private var kernelActive = false
    @State private var isActivating = false
    @State private var isWorking = false
    @State private var statusMessage = ""
    @State private var selectedIDs = Set<UUID>()
    @State private var showCreate = false
    @State private var showImporter = false
    @State private var editingProject: KernelPatchProject?

    private enum BatchAction {
        case apply
        case restore
        case mixed
        case none
    }

    private var selectedProjects: [KernelPatchProject] {
        store.projects.filter { selectedIDs.contains($0.id) }
    }

    private var batchAction: BatchAction {
        let projects = selectedProjects
        guard !projects.isEmpty else { return .none }
        let applied = projects.filter { store.isApplied(projectID: $0.id) }.count
        if applied == 0 { return .apply }
        if applied == projects.count { return .restore }
        return .mixed
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    kernelSection
                    projectsSection
                }
                .listStyle(.insetGrouped)
                bottomActionBar
            }
            .navigationTitle("Kernel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .sheet(isPresented: $showCreate) {
                KernelPatchEditorView(existingProject: nil) { project in
                    store.upsert(project: project)
                    statusMessage = "Proyecto creado: \(project.name)"
                }
            }
            .sheet(item: $editingProject) { project in
                KernelPatchEditorView(existingProject: project) { updated in
                    store.upsert(project: updated)
                    statusMessage = "Proyecto actualizado: \(updated.name)"
                }
            }
            .sheet(isPresented: $showImporter) {
                FileDocumentPicker(
                    allowedContentTypes: [
                        UTType(filenameExtension: "3105") ?? .data,
                        .data
                    ],
                    copiesSelectedDocument: true,
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showImporter = false
                        if case .success(let urls) = result, let url = urls.first {
                            importPackage(at: url)
                        }
                    },
                    onCancel: { showImporter = false }
                )
                .ignoresSafeArea()
            }
            .onAppear {
                refreshKernelStatus()
                store.reload()
            }
            .onChange(of: store.projects.map(\.id)) { newIDs in
                let valid = Set(newIDs)
                selectedIDs = selectedIDs.intersection(valid)
            }
        }
    }

    // MARK: - Sections

    private var kernelSection: some View {
        Section {
            statusRow("Build", "\(AppInfo.osVersion) (\(AppInfo.osBuild))")
            statusRow("Dispositivo", AppInfo.machineName)
            HStack {
                Text("Terminus")
                Spacer()
                Text(supported ? "Compatible" : "No compatible")
                    .foregroundColor(supported ? .green : .red)
            }
            HStack {
                Text("Kernel")
                Spacer()
                Text(kernelActive ? "Activo" : "Inactivo")
                    .foregroundColor(kernelActive ? .green : .secondary)
            }
            if isActivating || isWorking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(isActivating ? "Activando Terminus…" : "Trabajando…")
                        .foregroundStyle(.secondary)
                }
            }
            if store.isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Cargando proyectos…")
                        .foregroundStyle(.secondary)
                }
            }
            if supported && !kernelActive {
                Button {
                    activateKernel()
                } label: {
                    Label("Activar kernel (Terminus)", systemImage: "bolt.fill")
                }
                .disabled(isActivating || isWorking)
            } else if !supported {
                Text("Los parches dirigidos a bundle solo están disponibles en iOS 27.0-27.2.1 (builds 24A*/24B*).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Kernel (bundle)")
        } footer: {
            Text("Cada regla escribe un archivo dentro del .app mediante KRWAccessProvider.tryWritePatch (ownership APFS + ventana bundle) y se verifica releyendo. Se guarda una copia original para poder restaurar. Modificar un bundle puede invalidar la firma de esa app.")
        }
    }

    private var projectsSection: some View {
        Section {
            if store.projects.isEmpty {
                Text("No hay parches kernel. Pulsa + para crear uno o importar un paquete .3105.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.projects) { project in
                    projectRow(project)
                }
            }
        } header: {
            Text("Parches kernel (\(store.projects.count))")
        }
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.body.monospaced())
                .multilineTextAlignment(.trailing)
        }
    }

    private func projectRow(_ project: KernelPatchProject) -> some View {
        let selected = selectedIDs.contains(project.id)
        let applied = store.isApplied(projectID: project.id)
        return Button {
            if selected {
                selectedIDs.remove(project.id)
            } else {
                selectedIDs.insert(project.id)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: applied ? "checkmark.seal.fill" : "cpu")
                    .foregroundColor(applied ? .green : .accentColor)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(project.name)
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(project.bundleID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("\(project.rules.count) regla(s): \(project.rules.map(\.relativePath).joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Text(applied ? "Aplicado" : "Disponible")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(applied ? Color.green : Color.secondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.4) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                editingProject = project
            } label: {
                Label("Editar", systemImage: "pencil")
            }
            Button(role: .destructive) {
                selectedIDs.remove(project.id)
                store.delete(project: project)
            } label: {
                Label("Eliminar", systemImage: "trash")
            }
            .disabled(applied)
        }
    }

    // MARK: - Toolbar / bottom bar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Button {
                    showCreate = true
                } label: {
                    Label("Nuevo parche kernel", systemImage: "doc.badge.plus")
                }
                Button {
                    showImporter = true
                } label: {
                    Label("Importar .3105", systemImage: "square.and.arrow.down")
                }
            } label: {
                if store.isBusy || store.isLoading || isWorking {
                    ProgressView()
                } else {
                    Image(systemName: "plus")
                }
            }
            .disabled(store.isBusy || store.isLoading || isWorking)
        }
    }

    private var primaryButtonTitle: String {
        switch batchAction {
        case .restore: return "Restaurar"
        case .apply, .mixed, .none: return "Aplicar"
        }
    }

    private var primaryButtonColor: Color {
        switch batchAction {
        case .restore: return .red
        case .apply, .mixed, .none: return .green
        }
    }

    private var canRunPrimaryAction: Bool {
        switch batchAction {
        case .apply, .restore: return !selectedProjects.isEmpty
        case .mixed, .none: return false
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: handlePrimaryAction) {
                HStack(spacing: 10) {
                    if isWorking || store.isBusy || store.isLoading {
                        ProgressView().tint(.white)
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
            .disabled(isWorking || store.isBusy || store.isLoading || !canRunPrimaryAction)
            .opacity((isWorking || store.isBusy || store.isLoading || !canRunPrimaryAction) ? 0.55 : 1)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Actions

    private func refreshKernelStatus() {
        supported = KRWAccessProvider.isSupported
        guard supported else {
            kernelActive = false
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            // Cheap probe: consumes cached tokens if present, never runs the
            // full Terminus escape.
            let probe = KRWAccessProvider.listInstalledBundles(allowKernelRun: false)
            let active = KRWAccessProvider.isKernelActive || probe.error == 0
            DispatchQueue.main.async {
                kernelActive = active
            }
        }
    }

    private func activateKernel() {
        guard !isActivating else { return }
        isActivating = true
        statusMessage = "Activando Terminus… puede tardar la primera vez"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.activateKernelAccess()
            let active = KRWAccessProvider.isKernelActive
            DispatchQueue.main.async {
                isActivating = false
                kernelActive = active
                statusMessage = result.ok
                    ? "Kernel activo: \(result.message)"
                    : "Activación falló: \(result.message)"
            }
        }
    }

    private func handlePrimaryAction() {
        let projects = selectedProjects
        guard !projects.isEmpty, !isWorking, !store.isBusy, !store.isLoading else { return }
        switch batchAction {
        case .apply:
            applyProjects(projects)
        case .restore:
            restoreProjects(projects)
        case .mixed, .none:
            break
        }
    }

    private func applyProjects(_ projects: [KernelPatchProject]) {
        isWorking = true
        var successes = 0
        var failures: [String] = []
        func run(_ index: Int) {
            guard index < projects.count else {
                isWorking = false
                statusMessage = failures.isEmpty
                    ? "Aplicados \(successes) parche(s) kernel"
                    : "Aplicados \(successes), fallaron \(failures.count): \(failures.joined(separator: ", "))"
                return
            }
            let project = projects[index]
            statusMessage = "Aplicando \(project.name)…"
            store.apply(project: project) { result in
                switch result {
                case .success:
                    successes += 1
                case .failure(let error):
                    failures.append("\(project.name): \(error.localizedDescription)")
                }
                run(index + 1)
            }
        }
        run(0)
    }

    private func restoreProjects(_ projects: [KernelPatchProject]) {
        isWorking = true
        var successes = 0
        var failures: [String] = []
        func run(_ index: Int) {
            guard index < projects.count else {
                isWorking = false
                statusMessage = failures.isEmpty
                    ? "Restaurados \(successes) parche(s) kernel"
                    : "Restaurados \(successes), fallaron \(failures.count): \(failures.joined(separator: ", "))"
                return
            }
            let project = projects[index]
            statusMessage = "Restaurando \(project.name)…"
            store.restore(project: project) { result in
                switch result {
                case .success:
                    successes += 1
                case .failure(let error):
                    failures.append("\(project.name): \(error.localizedDescription)")
                }
                run(index + 1)
            }
        }
        run(0)
    }

    private func importPackage(at url: URL) {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = "Importando \(url.lastPathComponent)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            let outcome: Result<[KernelPatchProject], KernelPatchError>
            do {
                let data = try Data(contentsOf: url)
                outcome = .success(try KernelPatchService.importProjects(fromPackageData: data))
            } catch let error as KernelPatchError {
                outcome = .failure(error)
            } catch let error as PatchPackageError {
                outcome = .failure(.importFailed(error.localizedDescription))
            } catch {
                outcome = .failure(.importFailed(error.localizedDescription))
            }
            DispatchQueue.main.async {
                isWorking = false
                switch outcome {
                case .success(let projects):
                    projects.forEach { store.upsert(project: $0) }
                    statusMessage = "Importados \(projects.count) proyecto(s) kernel"
                case .failure(let error):
                    statusMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Editor

private struct KernelRuleEditorContext: Identifiable {
    let id = UUID()
    let rule: PatchRule
}

struct KernelPatchEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let existingProject: KernelPatchProject?
    let onSave: (KernelPatchProject) -> Void

    @State private var name: String
    @State private var bundleID: String
    @State private var rules: [PatchRule]
    @State private var ruleEditor: KernelRuleEditorContext?
    @State private var showBundlePicker = false
    @State private var validationMessage: String?

    init(existingProject: KernelPatchProject?, onSave: @escaping (KernelPatchProject) -> Void) {
        self.existingProject = existingProject
        self.onSave = onSave
        _name = State(initialValue: existingProject?.name ?? "")
        _bundleID = State(initialValue: existingProject?.bundleID ?? "")
        _rules = State(initialValue: existingProject?.rules ?? [])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Proyecto") {
                    TextField("Nombre del parche", text: $name)
                        .textInputAutocapitalization(.words)
                }

                Section {
                    TextField("com.example.app", text: $bundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button {
                        showBundlePicker = true
                    } label: {
                        Label("Elegir app instalada…", systemImage: "square.grid.2x2")
                    }
                } header: {
                    Text("Bundle objetivo")
                } footer: {
                    Text("Las rutas de las reglas son relativas a la raíz del .app y deben apuntar a un archivo (p. ej. Info.plist, Frameworks/..., Data/archivo). No incluyas el nombre de la app (.app).")
                }

                Section {
                    ForEach(rules) { rule in
                        Button {
                            ruleEditor = KernelRuleEditorContext(rule: rule)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.relativePath)
                                        .font(.caption.monospaced())
                                        .foregroundColor(.primary)
                                    Text(rule.replacementFilename)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.accent)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { rules.remove(atOffsets: $0) }

                    Button {
                        addRuleTapped()
                    } label: {
                        Label("Añadir regla", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Reglas (archivos dentro del .app)")
                }

                if let validationMessage {
                    Section {
                        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(existingProject == nil ? "Nuevo parche kernel" : "Editar parche kernel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar", action: save)
                }
            }
            .sheet(isPresented: $showBundlePicker) {
                KernelBundlePickerView { app in
                    bundleID = app.bundleID
                    validationMessage = nil
                }
            }
            .sheet(item: $ruleEditor) { context in
                let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveBundle = trimmedBundle.isEmpty ? context.rule.bundleID : trimmedBundle
                KernelRuleEditorView(
                    bundleID: effectiveBundle,
                    originalRule: context.rule
                ) { savedRule in
                    var normalized = savedRule
                    if !trimmedBundle.isEmpty {
                        normalized.bundleID = trimmedBundle
                    }
                    if let index = rules.firstIndex(where: { $0.id == context.rule.id }) {
                        rules[index] = normalized
                    } else {
                        rules.append(normalized)
                    }
                    validationMessage = nil
                }
            }
        }
    }

    private func addRuleTapped() {
        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundle.isEmpty else {
            validationMessage = "Introduce o elige un bundle ID antes de añadir reglas"
            return
        }
        do {
            let canonical = try PatchPathValidator.canonicalBundleIdentifier(trimmedBundle)
            guard canonical == trimmedBundle else {
                throw PatchPackageError.invalidBundleIdentifier
            }
        } catch {
            validationMessage = "Bundle ID inválido"
            return
        }
        validationMessage = nil
        let template = PatchRule(
            bundleID: trimmedBundle,
            relativePath: "",
            replacementFilename: "",
            replacementData: Data()
        )
        ruleEditor = KernelRuleEditorContext(rule: template)
    }

    private func save() {
        let projectName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !projectName.isEmpty, projectName.utf8.count <= 120 else {
            validationMessage = "Nombre de proyecto inválido"
            return
        }
        let canonicalBundle: String
        do {
            canonicalBundle = try PatchPathValidator.canonicalBundleIdentifier(bundleID)
            guard canonicalBundle == bundleID.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw PatchPackageError.invalidBundleIdentifier
            }
        } catch {
            validationMessage = "Bundle ID inválido"
            return
        }
        guard !rules.isEmpty else {
            validationMessage = "Añade al menos una regla"
            return
        }
        var seen = Set<String>()
        var normalizedRules: [PatchRule] = []
        for rule in rules {
            guard let canonicalPath = KernelPatchService.normalizedRelativePathForEditing(rule.relativePath) else {
                validationMessage = "Ruta relativa inválida: \(rule.relativePath)"
                return
            }
            guard rule.hasReplacement else {
                validationMessage = "Falta el archivo de reemplazo para: \(canonicalPath)"
                return
            }
            guard seen.insert(canonicalPath).inserted else {
                validationMessage = "Ruta duplicada: \(canonicalPath)"
                return
            }
            var normalized = rule
            normalized.bundleID = canonicalBundle
            normalized.relativePath = canonicalPath
            normalizedRules.append(normalized)
        }
        let project = KernelPatchProject(
            id: existingProject?.id ?? UUID(),
            name: projectName,
            bundleID: canonicalBundle,
            createdAt: existingProject?.createdAt ?? Date(),
            updatedAt: Date(),
            rules: normalizedRules
        )
        onSave(project)
        dismiss()
    }
}

// MARK: - Kernel bundle pickers / rule editor

private struct KernelBundlePickerView: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (KernelBundleApp) -> Void

    @State private var apps: [KernelBundleApp] = []
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var errorText: String?
    @State private var query = ""

    private var filteredApps: [KernelBundleApp] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return apps }
        return apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.bundleID.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Leyendo apps mediante kernel…")
                            .foregroundStyle(.secondary)
                    }
                }
                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                ForEach(filteredApps) { app in
                    Button {
                        onPick(app)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "square.stack.3d.up.fill")
                                .foregroundStyle(AppTheme.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.displayName)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                Text(app.bundleID)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Text("v\(app.version) · \(app.appPath)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Apps instaladas")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Buscar app")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                load()
            }
        }
    }

    private func load() {
        isLoading = true
        errorText = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.listInstalledBundles(allowKernelRun: false)
            DispatchQueue.main.async {
                isLoading = false
                apps = result.apps
                if result.error != 0 && result.apps.isEmpty {
                    if result.error == EACCES {
                        errorText = "Kernel inactivo: activa Terminus en la pestaña Kernel."
                    } else {
                        errorText = "No se pudieron listar apps mediante kernel (errno=\(result.error))."
                    }
                } else if result.apps.isEmpty {
                    errorText = "No se encontraron bundles .app."
                }
            }
        }
    }
}

private struct KernelBundleFilePickerView: View {
    @Environment(\.dismiss) private var dismiss
    let bundleID: String
    let onPick: (String) -> Void

    @State private var appPath: String?
    @State private var currentPath: String?
    @State private var entries: [KernelDirectoryEntry] = []
    @State private var isLoading = true
    @State private var errorText: String?

    private var appFolderName: String {
        guard let appPath else { return bundleID }
        return (appPath as NSString).lastPathComponent
    }

    private var relativeCurrentPath: String {
        guard let appPath, let currentPath, currentPath.hasPrefix(appPath) else { return "" }
        if currentPath == appPath { return "" }
        return String(currentPath.dropFirst(appPath.count + 1))
    }

    private var canGoUp: Bool {
        guard let appPath, let currentPath else { return false }
        return currentPath != appPath && currentPath.hasPrefix(appPath + "/")
    }

    private var navigationTitleText: String {
        if let currentPath {
            return (currentPath as NSString).lastPathComponent
        }
        return "Elegir archivo"
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Leyendo bundle mediante kernel…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText, entries.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.orange)
                        Text(errorText)
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Text(bundleID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(entries) { entry in
                                Button {
                                    tap(entry)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: entry.isDirectory ? "folder.fill" : "doc.text")
                                            .foregroundStyle(entry.isDirectory ? AppTheme.accent : .secondary)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                                .font(.body.monospaced())
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            Text(entry.isDirectory ? "Carpeta" : "\(entry.size) bytes")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 4)
                                        if entry.isDirectory {
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Text(relativeCurrentPath.isEmpty ? "Raíz de \(appFolderName)" : relativeCurrentPath)
                        } footer: {
                            Text("Toca una carpeta para entrar y un archivo para elegirlo como destino del parche.")
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if canGoUp {
                        Button {
                            goUp()
                        } label: {
                            Label("Atrás", systemImage: "chevron.left")
                        }
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
            .onAppear {
                if appPath == nil {
                    loadInitial()
                }
            }
        }
    }

    private func loadInitial() {
        isLoading = true
        errorText = nil
        let targetBundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetBundleID.isEmpty else {
            isLoading = false
            errorText = "Bundle ID vacío."
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let resolved = KRWAccessProvider.resolveBundlePathWithKernel(
                bundleID: targetBundleID,
                allowKernelRun: false
            )
            guard let resolvedPath = resolved.path else {
                DispatchQueue.main.async {
                    isLoading = false
                    if resolved.error == EACCES {
                        errorText = "Kernel inactivo: activa Terminus en la pestaña Kernel."
                    } else {
                        errorText = "No se encontró el bundle \(targetBundleID) (errno=\(resolved.error))."
                    }
                }
                return
            }
            let canonical = ContainerDiscoveryMerger.canonicalPath(resolvedPath)
            let result = KRWAccessProvider.listDirectory(path: canonical, allowKernelRun: false)
            DispatchQueue.main.async {
                isLoading = false
                appPath = canonical
                currentPath = canonical
                entries = result.entries.filter { !$0.isSymbolicLink }
                if result.error != 0 {
                    errorText = "No se pudo leer el bundle (errno=\(result.error))."
                }
            }
        }
    }

    private func loadDirectory(_ path: String) {
        isLoading = true
        errorText = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.listDirectory(path: path, allowKernelRun: false)
            DispatchQueue.main.async {
                isLoading = false
                currentPath = path
                entries = result.entries.filter { !$0.isSymbolicLink }
                if result.error != 0 {
                    errorText = "No se pudo leer la carpeta (errno=\(result.error))."
                }
            }
        }
    }

    private func tap(_ entry: KernelDirectoryEntry) {
        if entry.isDirectory {
            loadDirectory(entry.path)
            return
        }
        guard let appPath else {
            errorText = "Ruta del bundle desconocida."
            return
        }
        let prefix = appPath + "/"
        guard entry.path.hasPrefix(prefix) else {
            errorText = "El archivo está fuera del bundle."
            return
        }
        onPick(String(entry.path.dropFirst(prefix.count)))
        dismiss()
    }

    private func goUp() {
        guard let appPath, let currentPath else { return }
        let parent = (currentPath as NSString).deletingLastPathComponent
        guard parent == appPath || parent.hasPrefix(appPath + "/") else { return }
        loadDirectory(parent)
    }
}

private struct KernelRuleEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let bundleID: String
    let originalRule: PatchRule?
    let onSave: (PatchRule) -> Void

    @State private var ruleID: UUID
    @State private var relativePath: String
    @State private var replacementFilename: String
    @State private var replacementSize: Int64
    @State private var hasReplacementFile: Bool
    @State private var stagedPayloadURL: URL?
    @State private var didSave = false
    @State private var showFileImporter = false
    @State private var isImporting = false
    @State private var showBundleBrowser = false
    @State private var validationMessage: String?

    init(
        bundleID: String,
        originalRule: PatchRule?,
        onSave: @escaping (PatchRule) -> Void
    ) {
        self.bundleID = bundleID
        self.originalRule = originalRule
        self.onSave = onSave
        let ruleID = originalRule?.id ?? UUID()
        _ruleID = State(initialValue: ruleID)
        _relativePath = State(initialValue: originalRule?.relativePath ?? "")
        _replacementFilename = State(initialValue: originalRule?.replacementFilename ?? "")
        _replacementSize = State(
            initialValue: KernelPatchService.payloadSize(for: ruleID)
                ?? Int64(originalRule?.replacementData.count ?? 0)
        )
        let hasFile = originalRule.map { rule in
            rule.hasReplacement
                && (KernelPatchService.payloadExists(for: rule.id) || !rule.replacementData.isEmpty)
        } ?? false
        _hasReplacementFile = State(initialValue: hasFile)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Bundle")
                        Spacer()
                        Text(bundleID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    TextField("Data/archivo (sin incluir .app)", text: $relativePath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button {
                        showBundleBrowser = true
                    } label: {
                        Label("Examinar archivos del bundle…", systemImage: "folder")
                    }
                } header: {
                    Text("Destino dentro del .app")
                } footer: {
                    Text("La ruta es relativa a la raíz del .app y debe apuntar a un archivo (no a una carpeta). No incluyas el nombre de la app (.app).")
                }

                Section("Archivo de reemplazo") {
                    Button {
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: replacementFilename.isEmpty ? "doc.badge.plus" : "doc.fill")
                                .foregroundStyle(AppTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(replacementFilename.isEmpty ? "Elegir archivo" : replacementFilename)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(replacementFilename.isEmpty
                                     ? "Obligatorio para la regla"
                                     : "Toca para cambiar el archivo")
                                    .font(.caption)
                                    .foregroundStyle(replacementFilename.isEmpty ? Color.orange : Color.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(isImporting)
                    if isImporting {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Leyendo archivo…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !replacementFilename.isEmpty {
                        LabeledContent(
                            "Tamaño",
                            value: ByteCountFormatter.string(
                                fromByteCount: replacementSize,
                                countStyle: .file
                            )
                        )
                    }
                }

                if let validationMessage {
                    Section {
                        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(originalRule == nil ? "Añadir regla kernel" : "Editar regla kernel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar", action: save)
                        .disabled(isImporting)
                }
            }
            .sheet(isPresented: $showFileImporter) {
                FileDocumentPicker(
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showFileImporter = false
                        importFile(result)
                    },
                    onCancel: {
                        showFileImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showBundleBrowser) {
                KernelBundleFilePickerView(bundleID: bundleID) { pickedPath in
                    relativePath = pickedPath
                    validationMessage = nil
                }
            }
            .onDisappear {
                if !didSave, let staged = stagedPayloadURL {
                    try? FileManager.default.removeItem(at: staged)
                    stagedPayloadURL = nil
                }
            }
        }
    }

    private func importFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        isImporting = true
        validationMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try url.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
                )
                guard values.isDirectory != true,
                      values.isSymbolicLink != true,
                      values.isRegularFile == true else {
                    throw PatchPackageError.invalidProject
                }
                let stagingDir = try KernelPatchPaths.stagingDirectory()
                let stagedURL = stagingDir.appendingPathComponent(
                    "\(UUID().uuidString).staged",
                    isDirectory: false
                )
                try? FileManager.default.removeItem(at: stagedURL)
                try FileManager.default.copyItem(at: url, to: stagedURL)
                let attrs = try FileManager.default.attributesOfItem(atPath: stagedURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                DispatchQueue.main.async {
                    if let previous = stagedPayloadURL {
                        try? FileManager.default.removeItem(at: previous)
                    }
                    // Picking a new file for an existing rule gets a fresh rule
                    // ID so the committed payload is never overwritten until the
                    // project itself is saved.
                    if hasReplacementFile || KernelPatchService.payloadExists(for: ruleID) {
                        ruleID = UUID()
                    }
                    stagedPayloadURL = stagedURL
                    replacementSize = size
                    replacementFilename = url.lastPathComponent
                    hasReplacementFile = true
                    isImporting = false
                }
            } catch {
                DispatchQueue.main.async {
                    validationMessage = "No se pudo copiar el archivo de reemplazo."
                    isImporting = false
                }
            }
        }
    }

    private func save() {
        guard let canonicalPath = KernelPatchService.normalizedRelativePathForEditing(relativePath) else {
            validationMessage = "Ruta relativa inválida. Ejemplo: Data/archivo.bin (sin incluir .app)."
            return
        }
        guard hasReplacementFile, !replacementFilename.isEmpty else {
            validationMessage = "Elige un archivo de reemplazo."
            return
        }
        do {
            let payloadURL = try KernelPatchPaths.payloadURL(for: ruleID)
            if let staged = stagedPayloadURL {
                if FileManager.default.fileExists(atPath: payloadURL.path) {
                    _ = try FileManager.default.replaceItemAt(payloadURL, withItemAt: staged)
                } else {
                    try FileManager.default.moveItem(at: staged, to: payloadURL)
                }
                stagedPayloadURL = nil
            } else if !FileManager.default.fileExists(atPath: payloadURL.path) {
                if let inline = originalRule?.replacementData, !inline.isEmpty {
                    try inline.write(to: payloadURL, options: [.atomic])
                } else {
                    validationMessage = "Falta el archivo de reemplazo en disco. Vuelve a elegirlo."
                    return
                }
            }
        } catch {
            validationMessage = "No se pudo guardar el archivo de reemplazo."
            log("[kernel-patch] stage payload failed rule=\(ruleID.uuidString): \(error.localizedDescription)")
            return
        }
        didSave = true
        onSave(PatchRule(
            id: ruleID,
            bundleID: bundleID,
            relativePath: canonicalPath,
            replacementFilename: replacementFilename,
            replacementData: Data()
        ))
        dismiss()
    }
}
