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
                if store.isBusy || isWorking {
                    ProgressView()
                } else {
                    Image(systemName: "plus")
                }
            }
            .disabled(store.isBusy || isWorking)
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
                    if isWorking || store.isBusy {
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
            .disabled(isWorking || store.isBusy || !canRunPrimaryAction)
            .opacity((isWorking || store.isBusy || !canRunPrimaryAction) ? 0.55 : 1)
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
        guard !projects.isEmpty, !isWorking, !store.isBusy else { return }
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
                } header: {
                    Text("Bundle objetivo")
                } footer: {
                    Text("Las rutas de las reglas son relativas a la raíz del .app (por ejemplo Info.plist, Assets.car, Frameworks/...).")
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
                        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        let template = PatchRule(
                            bundleID: trimmedBundle,
                            relativePath: "",
                            replacementFilename: "",
                            replacementData: Data()
                        )
                        ruleEditor = KernelRuleEditorContext(rule: template)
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
            .sheet(item: $ruleEditor) { context in
                PatchRuleEditorView(rule: context.rule) { savedRule in
                    var normalized = savedRule
                    let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedBundle.isEmpty {
                        normalized.bundleID = trimmedBundle
                    }
                    if let index = rules.firstIndex(where: { $0.id == normalized.id }) {
                        rules[index] = normalized
                    } else {
                        rules.append(normalized)
                    }
                }
            }
        }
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
            do {
                let canonicalPath = try PatchPathValidator.canonicalRelativePath(rule.relativePath)
                guard canonicalPath == rule.relativePath else {
                    throw PatchPackageError.unsafeTargetPath
                }
                guard rule.hasReplacement else {
                    throw PatchPackageError.invalidProject
                }
                guard seen.insert(canonicalPath).inserted else {
                    throw PatchPackageError.duplicateTarget
                }
                var normalized = rule
                normalized.bundleID = canonicalBundle
                normalizedRules.append(normalized)
            } catch {
                validationMessage = "Regla inválida o duplicada: \(rule.relativePath)"
                return
            }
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
