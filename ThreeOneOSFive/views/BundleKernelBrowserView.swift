import SwiftUI
import Foundation
import Darwin

/// Experimental kernel-only file browser for app bundles.
/// Every listing/read/write goes through KRWAccessProvider (Terminus), never
/// through the userland WQ/MG container protocols. Read-only outside the
/// bundle root; writes use the bundle window + APFS ownership path.
struct BundleKernelBrowserView: View {
    @State private var supported = false
    @State private var kernelActive = false
    @State private var isBusy = false
    @State private var statusMessage = ""
    @State private var apps: [KernelBundleApp] = []
    @State private var homeError: String?
    @State private var currentPath: String?
    @State private var entries: [KernelDirectoryEntry] = []
    @State private var directoryError: String?
    @State private var selectedFile: KernelDirectoryEntry?
    @State private var showingPathPrompt = false
    @State private var pathInput = ""

    private var bundleRoot: String { KRWAccessProvider.bundleContainersRootPath }

    var body: some View {
        NavigationStack {
            Group {
                if let path = currentPath {
                    directoryContent(path: path)
                } else {
                    homeContent
                }
            }
            .navigationTitle(currentPath.map { ($0 as NSString).lastPathComponent } ?? "Bundle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .sheet(item: $selectedFile) { entry in
                NavigationStack {
                    KernelFileDetailView(entry: entry)
                }
            }
            .alert("Ir a ruta", isPresented: $showingPathPrompt) {
                TextField("/private/var/containers/Bundle/Application", text: $pathInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancelar", role: .cancel) {}
                Button("Ir") { goToTypedPath() }
            }
            .onAppear { refreshInitial() }
        }
    }

    // MARK: - Home

    private var homeContent: some View {
        List {
            Section {
                statusLine(title: "Build", value: "\(AppInfo.osVersion) (\(AppInfo.osBuild))")
                statusLine(title: "Dispositivo", value: AppInfo.machineName)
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
                if isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Trabajando…")
                            .foregroundStyle(.secondary)
                    }
                }
                if !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if supported && !kernelActive {
                    Button {
                        activateKernel()
                    } label: {
                        Label("Activar kernel (Terminus)", systemImage: "bolt.fill")
                    }
                    .disabled(isBusy)
                } else if !supported {
                    Text("El acceso kernel solo está disponible en iOS 27.0-27.2.1 (builds 24A*/24B*). Este tab es experimental y no modifica el motor de parches userland.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Kernel")
            }

            Section {
                Button {
                    loadDirectory(path: bundleRoot)
                } label: {
                    Label(bundleRoot, systemImage: "folder")
                        .font(.caption.monospaced())
                }
                Button {
                    pathInput = currentPath ?? bundleRoot
                    showingPathPrompt = true
                } label: {
                    Label("Ir a otra ruta…", systemImage: "arrow.right.doc.on.clipboard")
                }
            } header: {
                Text("Sistema de archivos (kernel)")
            } footer: {
                Text("Listado y lectura usan el proceso tras el sandbox escape de Terminus. La escritura usa KRWAccessProvider.tryWritePatch (ownership APFS + ventana bundle).")
            }

            Section {
                if let homeError = homeError {
                    Text(homeError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if apps.isEmpty {
                    Text(kernelActive ? "No se encontraron bundles o falta permiso de lectura." : "Activa el kernel para listar las apps instaladas.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(apps) { app in
                        Button {
                            loadDirectory(path: app.appPath)
                        } label: {
                            appRow(app)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                HStack {
                    Text("Apps instaladas (bundle kernel)")
                    Spacer()
                    Button("Recargar") { loadApps() }
                        .font(.caption)
                        .disabled(isBusy)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func appRow(_ app: KernelBundleApp) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(app.displayName)
                .font(.body.weight(.medium))
                .foregroundColor(.primary)
            Text("\(app.bundleID) · \(app.version)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(app.appPath)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func statusLine(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.body.monospaced())
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Directory

    private func directoryContent(path: String) -> some View {
        List {
            Section {
                Text(path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Leyendo…")
                            .foregroundStyle(.secondary)
                    }
                }
                if !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let directoryError = directoryError {
                    Text(directoryError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if supported && !kernelActive {
                    Button {
                        activateKernel()
                    } label: {
                        Label("Activar kernel (Terminus)", systemImage: "bolt.fill")
                    }
                    .disabled(isBusy)
                }
            }

            Section {
                if entries.isEmpty && !isBusy && directoryError == nil {
                    Text("Carpeta vacía")
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    if entry.isDirectory {
                        Button {
                            loadDirectory(path: entry.path)
                        } label: {
                            entryRow(entry, icon: "folder.fill", tint: .accentColor)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            selectedFile = entry
                        } label: {
                            entryRow(
                                entry,
                                icon: entry.isSymbolicLink ? "link" : "doc",
                                tint: entry.isSymbolicLink ? .secondary : .primary
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("\(entries.count) elementos")
            }
        }
        .listStyle(.insetGrouped)
    }

    private func entryRow(_ entry: KernelDirectoryEntry, icon: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.body)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if !entry.isDirectory {
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                    }
                    Text("\(entry.permissionsText) \(entry.uid):\(entry.gid)")
                }
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if entry.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if currentPath != nil {
                Button {
                    goUp()
                } label: {
                    Label("Atrás", systemImage: "chevron.left")
                }
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Button {
                    showHome()
                } label: {
                    Label("Inicio", systemImage: "house")
                }
                Button {
                    pathInput = currentPath ?? bundleRoot
                    showingPathPrompt = true
                } label: {
                    Label("Ir a ruta…", systemImage: "arrow.right.doc.on.clipboard")
                }
                Button {
                    reloadCurrent()
                } label: {
                    Label("Recargar", systemImage: "arrow.clockwise")
                }
                if currentPath != nil {
                    Button {
                        testWriteInCurrentDirectory()
                    } label: {
                        Label("Probar escritura aquí", systemImage: "square.and.pencil")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: - Actions

    private func refreshInitial() {
        supported = KRWAccessProvider.isSupported
        if let path = currentPath {
            loadDirectory(path: path)
        } else {
            loadApps()
        }
    }

    private func loadApps() {
        guard !isBusy else { return }
        isBusy = true
        homeError = nil
        let supportedNow = KRWAccessProvider.isSupported
        supported = supportedNow
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.listInstalledBundles(allowKernelRun: false)
            let active = KRWAccessProvider.isKernelActive
            DispatchQueue.main.async {
                isBusy = false
                kernelActive = active
                apps = result.apps
                if result.error != 0 && result.apps.isEmpty {
                    if !supportedNow {
                        homeError = "Kernel no compatible en este build (errno=\(result.error))."
                    } else if active {
                        homeError = "Lectura del directorio de bundles falló (errno=\(result.error))."
                    } else {
                        homeError = "Kernel inactivo (errno=\(result.error)). Pulsa \"Activar kernel (Terminus)\"."
                    }
                } else {
                    homeError = nil
                }
            }
        }
    }

    private func activateKernel() {
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "Activando Terminus… puede tardar la primera vez (descarga del kernelcache)"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.activateKernelAccess()
            let active = KRWAccessProvider.isKernelActive
            DispatchQueue.main.async {
                isBusy = false
                kernelActive = active
                statusMessage = result.ok
                    ? "Kernel activo: \(result.message)"
                    : "Activación falló: \(result.message)"
                if active {
                    if let path = currentPath {
                        loadDirectory(path: path)
                    } else {
                        loadApps()
                    }
                }
            }
        }
    }

    private func loadDirectory(path: String) {
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        currentPath = canonical
        entries = []
        directoryError = nil
        isBusy = true
        let supportedNow = KRWAccessProvider.isSupported
        supported = supportedNow
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.listDirectory(path: canonical, allowKernelRun: false)
            let active = KRWAccessProvider.isKernelActive
            DispatchQueue.main.async {
                isBusy = false
                kernelActive = active
                guard currentPath == canonical else { return }
                entries = result.entries
                if result.error != 0 {
                    let hint: String
                    if !supportedNow {
                        hint = "Kernel no compatible."
                    } else if active {
                        hint = "Error de lectura."
                    } else {
                        hint = "Kernel inactivo, actívalo primero."
                    }
                    directoryError = "No se pudo listar (errno=\(result.error) \(posixErrorText(result.error))). \(hint)"
                } else {
                    directoryError = nil
                }
            }
        }
    }

    private func testWriteInCurrentDirectory() {
        guard let path = currentPath else { return }
        guard !isBusy else { return }
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard canonical.hasPrefix("/private/var/containers/Bundle/") else {
            statusMessage = "La escritura experimental solo está permitida dentro de /private/var/containers/Bundle/."
            return
        }
        let target = (canonical as NSString).appendingPathComponent("_vini_kernel_write_test.txt")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let payload = "VINI kernel write test \(stamp)\ntarget=\(target)\n".data(using: .utf8) ?? Data()
        isBusy = true
        statusMessage = "Probando escritura en \(target)…"
        log("[kernel] browser: write test start path=\(target) bytes=\(payload.count)")
        DispatchQueue.global(qos: .userInitiated).async {
            let wrote = KRWAccessProvider.tryWritePatch(path: target, data: payload)
            let read = KRWAccessProvider.readFileForBrowser(
                path: target,
                maxBytes: max(payload.count + 1, 1024),
                allowKernelRun: false
            )
            let matches = read.error == 0 && read.data == payload && !read.truncated
            log("[kernel] browser: write test wrote=\(wrote) readback=\(matches) errno=\(read.error)")
            DispatchQueue.main.async {
                isBusy = false
                if wrote && matches {
                    statusMessage = "Escritura kernel OK: \(target) (\(payload.count) bytes, verificado al releer)"
                } else if wrote {
                    statusMessage = "Escritura reportó OK pero la relectura no coincide (errno=\(read.error))"
                } else {
                    statusMessage = "Escritura kernel FALLÓ: \(target)"
                }
                loadDirectory(path: canonical)
            }
        }
    }

    private func reloadCurrent() {
        if let path = currentPath {
            loadDirectory(path: path)
        } else {
            loadApps()
        }
    }

    private func showHome() {
        currentPath = nil
        entries = []
        directoryError = nil
        loadApps()
    }

    private func goUp() {
        guard let path = currentPath else { return }
        let parent = (path as NSString).deletingLastPathComponent
        if parent.isEmpty || parent == path || parent == "/" {
            showHome()
        } else {
            loadDirectory(path: parent)
        }
    }

    private func goToTypedPath() {
        let trimmed = pathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        loadDirectory(path: expanded)
    }
}

private func posixErrorText(_ code: Int32) -> String {
    guard let pointer = strerror(code) else { return "" }
    return String(cString: pointer)
}

// MARK: - File detail / read-write validation

struct KernelFileDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let entry: KernelDirectoryEntry

    @State private var readData: Data?
    @State private var totalSize: Int64 = 0
    @State private var truncated = false
    @State private var readError: Int32?
    @State private var isLoading = true
    @State private var isWriting = false
    @State private var editorText = ""
    @State private var isTextEditable = false
    @State private var hexPreview = ""
    @State private var resultMessage = ""

    var body: some View {
        List {
            Section("Archivo") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ruta")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent("Tamaño") {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(readData?.count ?? Int(entry.size)), countStyle: .file))
                }
                LabeledContent("Permisos", value: entry.permissionsText)
                LabeledContent("Owner", value: "\(entry.uid):\(entry.gid)")
            }

            Section("Lectura (kernel)") {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Leyendo…")
                            .foregroundStyle(.secondary)
                    }
                } else if let readError = readError {
                    Text("Lectura falló errno=\(readError) \(posixErrorText(readError))")
                        .foregroundStyle(.red)
                        .font(.caption)
                } else if let data = readData {
                    Text("Lectura OK: \(data.count) bytes\(truncated ? " (vista parcial; archivo de \(totalSize) bytes)" : "")")
                        .font(.caption)
                        .foregroundStyle(.green)
                    if isTextEditable {
                        TextEditor(text: $editorText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 240)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        ScrollView {
                            Text(hexPreview)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 240)
                    }
                }
            }

            Section("Escritura (kernel)") {
                if isWriting {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Escribiendo…")
                            .foregroundStyle(.secondary)
                    }
                }
                if isTextEditable && readError == nil {
                    Button {
                        if let data = editorText.data(using: .utf8) {
                            write(data: data, label: "texto editado")
                        } else {
                            resultMessage = "No se pudo codificar el texto en UTF-8"
                        }
                    } label: {
                        Label("Guardar texto editado (kernel)", systemImage: "square.and.arrow.down")
                    }
                    .disabled(isWriting || isLoading || truncated || isBusy)
                }
                if let data = readData, readError == nil, !truncated {
                    Button {
                        write(data: data, label: "mismos bytes")
                    } label: {
                        Label("Reescribir los mismos bytes (prueba)", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(isWriting || isBusy)
                }
                if truncated {
                    Text("Archivo demasiado grande para escribir de forma segura desde esta vista.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !resultMessage.isEmpty {
                    Text(resultMessage)
                        .font(.caption)
                        .foregroundStyle(resultMessage.contains("OK") ? .green : .red)
                }
                Text("La escritura usa KRWAccessProvider.tryWritePatch (ownership APFS + ventana bundle de Terminus). Modifica un bundle real; puede invalidar la firma de esa app.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("Cerrar") { dismiss() }
            }
        }
        .onAppear { load() }
    }

    private var isBusy: Bool { isLoading || isWriting }

    private func load() {
        isLoading = true
        readError = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KRWAccessProvider.readFileForBrowser(
                path: entry.path,
                maxBytes: 512 * 1024,
                allowKernelRun: false
            )
            DispatchQueue.main.async {
                isLoading = false
                totalSize = result.totalSize
                truncated = result.truncated
                if let data = result.data, result.error == 0 {
                    readData = data
                    readError = nil
                    preparePreview(data: data)
                } else {
                    readData = nil
                    readError = result.error == 0 ? EIO : result.error
                }
            }
        }
    }

    private func preparePreview(data: Data) {
        if !data.contains(0), let text = String(data: data, encoding: .utf8) {
            isTextEditable = true
            editorText = text
            hexPreview = ""
        } else {
            isTextEditable = false
            editorText = ""
            hexPreview = hexString(for: Data(data.prefix(8192)))
        }
    }

    private func hexString(for data: Data) -> String {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return "(vacío)" }
        var lines: [String] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 16, bytes.count)
            let chunk = bytes[offset..<end]
            let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let hexPadded = hex.padding(toLength: 47, withPad: " ", startingAt: 0)
            let ascii = chunk.map { byte -> String in
                if byte >= 32 && byte < 127 {
                    return String(UnicodeScalar(byte))
                }
                return "."
            }.joined()
            lines.append(String(format: "%08x  ", offset) + hexPadded + "  " + ascii)
            offset = end
        }
        return lines.joined(separator: "\n")
    }

    private func write(data: Data, label: String) {
        guard !isWriting else { return }
        isWriting = true
        resultMessage = "Escribiendo (\(label))…"
        log("[kernel] browser: write start path=\(entry.path) bytes=\(data.count) label=\(label)")
        DispatchQueue.global(qos: .userInitiated).async {
            let wrote = KRWAccessProvider.tryWritePatch(path: entry.path, data: data)
            let verify = KRWAccessProvider.readFileForBrowser(
                path: entry.path,
                maxBytes: max(data.count + 1, 1024),
                allowKernelRun: false
            )
            let matches = verify.error == 0 && verify.data == data && !verify.truncated
            log("[kernel] browser: write done wrote=\(wrote) verified=\(matches) errno=\(verify.error) bytes=\(data.count)")
            DispatchQueue.main.async {
                isWriting = false
                if wrote && matches {
                    resultMessage = "Escritura kernel OK (\(label), \(data.count) bytes, verificada al releer)"
                    readData = data
                    totalSize = Int64(data.count)
                    truncated = false
                    preparePreview(data: data)
                } else if wrote {
                    resultMessage = "Escritura reportó OK, pero la relectura no coincide (errno=\(verify.error))"
                } else {
                    resultMessage = "Escritura kernel FALLÓ (\(label))"
                }
            }
        }
    }
}
