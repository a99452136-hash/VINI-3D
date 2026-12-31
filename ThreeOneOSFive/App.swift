import SwiftUI
import UIKit

@main
struct ThreeOneOSFiveApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var patchDraftCoordinator = PatchDraftCoordinator()
    @StateObject private var fileOperationCoordinator = FileOperationCoordinator()
    @StateObject private var patchManager = PatchManager.shared
    @StateObject private var patchStore = PatchProjectStore()
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.spanish.rawValue
    @State private var showOnboarding = false
    @State private var showAttribution = false
    @State private var updateOffer: AppUpdateChecker.Offer?
    @AppStorage("isLoggedIn") private var isLoggedIn = false
    @AppStorage("sessionExpiresAt") private var sessionExpiresAt: Double = 0
    @AppStorage("currentLicenseKey") private var currentLicenseKey: String = ""
    @State private var isCheckingAutoLogin = true
    @State private var filesScanReady = false
    @Environment(\.scenePhase) private var scenePhase

    init() {
        setupLogCapture()
        WQIntegratedInitialize()
        let wqRoute = Int(wq_access_route().rawValue)
        let wqHotdog = (wq_hotdog_status() as String?) ?? "nil"
        log("app: 3105 launching - iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) \(AppInfo.machineName)")
        log("app: wq route=\(wqRoute) hotdog_status=\(wqHotdog)")
        log(KRWAccessProvider.currentStatusLine())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if isCheckingAutoLogin {
                    // Pantalla de carga mientras verifica auto-login
                    ProgressView("VINI V2")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isLoggedIn {
                    mainContent
                } else {
                    LoginView(onLoginSuccess: { license, expiresAt in
                        currentLicenseKey = license
                        isLoggedIn = true
                        if let expiresAt = expiresAt {
                            sessionExpiresAt = expiresAt.timeIntervalSince1970
                        } else {
                            sessionExpiresAt = 0
                        }
                        // Sync patches via PatchManager (VINI V2)
                        Task {
                            await patchManager.syncPatches()
                            await patchStore.loadAssignedPatches()
                        }
                    })
                }
            }
            .task {
                // Intentar auto-login al iniciar
                await attemptAutoLogin()
                
                if isLoggedIn {
                    await patchManager.syncPatches()
                    await patchStore.loadAssignedPatches()
                }
            }
        }
    }
    
    // MARK: - Auto-Login
    // Intenta login automático con credenciales guardadas en Keychain.
    // Esto permite que al reinstalar la app, el usuario no necesite ingresar nueva licencia.
    
    private func attemptAutoLogin() async {
        // Si ya está logueado, verificar sesión
        if isLoggedIn {
            await checkSessionValidityAsync()
            await MainActor.run { isCheckingAutoLogin = false }
            return
        }
        
        // Intentar auto-login con Keychain
        await withCheckedContinuation { continuation in
            LoginManager.tryAutoLogin { success, licenseKey, expiresAt in
                Task { @MainActor in
                    if success, let license = licenseKey {
                        currentLicenseKey = license
                        isLoggedIn = true
                        if let expiresAt = expiresAt {
                            sessionExpiresAt = expiresAt.timeIntervalSince1970
                        }
                        log("app: auto-login successful")
                    } else {
                        log("app: auto-login failed, showing login screen")
                    }
                    isCheckingAutoLogin = false
                    continuation.resume()
                }
            }
        }
    }

    private func checkSessionValidity() {
        guard isLoggedIn else { return }

        if sessionExpiresAt > 0 {
            let expirationDate = Date(timeIntervalSince1970: sessionExpiresAt)
            if Date() > expirationDate {
                log("app: session expired locally, attempting silent re-login")
                attemptSilentRelogin()
                return
            }
        }

        if !currentLicenseKey.isEmpty {
            LoginManager.verifyLicense(licenseKey: currentLicenseKey) { isValid in
                if !isValid {
                    self.logout()
                    log("app: license invalidated on server")
                }
            }
        }
    }
    
    private func checkSessionValidityAsync() async {
        guard isLoggedIn else { return }

        if sessionExpiresAt > 0 {
            let expirationDate = Date(timeIntervalSince1970: sessionExpiresAt)
            if Date() > expirationDate {
                log("app: session expired locally, attempting silent re-login")
                await attemptSilentReloginAsync()
                return
            }
        }

        if !currentLicenseKey.isEmpty {
            await withCheckedContinuation { continuation in
                LoginManager.verifyLicense(licenseKey: currentLicenseKey) { isValid in
                    if !isValid {
                        Task { @MainActor in
                            logout()
                            log("app: license invalidated on server")
                        }
                    }
                    continuation.resume()
                }
            }
        }
    }

    private func attemptSilentRelogin() {
        LoginManager.tryAutoLogin { success, licenseKey, expiresAt in
            Task { @MainActor in
                if success, let licenseKey {
                    currentLicenseKey = licenseKey
                    isLoggedIn = true
                    sessionExpiresAt = expiresAt?.timeIntervalSince1970 ?? 0
                    await patchManager.syncPatches()
                    await patchStore.loadAssignedPatches()
                    log("app: silent re-login refreshed session")
                } else {
                    // Avoid wiping local state on transient/network failures; retry next launch/foreground.
                    log("app: silent re-login failed after session expiry; keeping local session for retry")
                }
            }
        }
    }

    private func attemptSilentReloginAsync() async {
        await withCheckedContinuation { continuation in
            LoginManager.tryAutoLogin { success, licenseKey, expiresAt in
                Task { @MainActor in
                    if success, let licenseKey {
                        currentLicenseKey = licenseKey
                        isLoggedIn = true
                        sessionExpiresAt = expiresAt?.timeIntervalSince1970 ?? 0
                        await patchManager.syncPatches()
                        await patchStore.loadAssignedPatches()
                        log("app: silent re-login refreshed session")
                    } else {
                        // Avoid wiping local state on transient/network failures; retry next launch/foreground.
                        log("app: silent re-login failed after session expiry; keeping local session for retry")
                    }
                    continuation.resume()
                }
            }
        }
    }

    private func logout() {
        isLoggedIn = false
        sessionExpiresAt = 0
        currentLicenseKey = ""
        RemotePatchService.shared.clearAuth()
        LoginManager.clearSession()
        log("app: user logged out")
    }
    
    /// Logout completo: borra TODAS las credenciales incluyendo Keychain.
    /// Requiere nueva licencia para volver a entrar.
    func forceLogout() {
        isLoggedIn = false
        sessionExpiresAt = 0
        currentLicenseKey = ""
        RemotePatchService.shared.clearAuth()
        LoginManager.clearAllCredentials()
        log("app: force logout - all credentials cleared")
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    private func checkForUpdate() {
        Task {
            guard let offer = await AppUpdateChecker.check() else { return }
            await MainActor.run { updateOffer = offer }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        ZStack {
            ContentView()
                .environmentObject(appState)
                .environmentObject(patchDraftCoordinator)
                .environmentObject(fileOperationCoordinator)
                .environmentObject(patchStore)
                .environmentObject(patchManager)
                .environment(\.appLanguage, language)
                .environment(\.locale, language.locale)
                .opacity(showOnboarding ? 0 : 1)
                .allowsHitTesting(!showOnboarding)

            if showOnboarding {
                OnboardingView {
                    OnboardingStore.markCompleted()
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        showOnboarding = false
                    }
                    appState.detectSupport()
                    checkForUpdate()
                }
                .environment(\.appLanguage, language)
                .environment(\.locale, language.locale)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                .zIndex(1)
            }

            if !showOnboarding && !filesScanReady {
                FilesPreloadGateView(isReady: $filesScanReady)
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .displayIdentityAttribution(isPresented: $showAttribution, enabled: !showOnboarding)
        .sheet(isPresented: $showAttribution) {
            DisplayAttributionSheet()
        }
        .alert(item: $updateOffer) { offer in
            Alert(
                title: Text(language.text("update.title")),
                message: Text(language.text("update.message", offer.version)),
                primaryButton: .default(Text(language.text("update.agree"))) {
                    UIApplication.shared.open(offer.url)
                },
                secondaryButton: .cancel(Text(language.text("update.dismiss"))) {
                    AppUpdateChecker.dismiss(version: offer.version)
                }
            )
        }
        .onAppear {
            if !showOnboarding {
                appState.detectSupport()
                checkForUpdate()
            }
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            checkSessionValidity()
            if isLoggedIn && !showOnboarding {
                appState.detectSupport()
                // Sync patches cuando la app vuelve a primer plano
                // para detectar patches revocados
                Task {
                    await patchManager.syncPatches()
                    await patchStore.loadAssignedPatches()
                }
            }
        }
        .onOpenURL { url in
            patchDraftCoordinator.presentImport(url)
        }
    }
}

class AppState: ObservableObject {
    @Published var exploitStatus: ExploitStatus = .notStarted
    @Published var unsupportedMessage: String?
    @Published var kernelExploitRunning = false

    private var autoRunAttempted = false
    private var wqIdentityWarmUpStarted = false

    var kernelExploitApplicable: Bool {
        KernelExploit.isApplicable(
            major: AppInfo.versionTuple.major,
            minor: AppInfo.versionTuple.minor,
            patch: AppInfo.versionTuple.patch,
            build: AppInfo.osBuild
        )
    }

    var isSupported: Bool { unsupportedMessage == nil }

    func detectSupport() {
        let v = AppInfo.versionTuple
        let supported = ExploitSupportPolicy.isSupported(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
#if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--simulate-access") {
            exploitStatus = .success(method: "Simulator preview")
        }
#endif

        unsupportedMessage = supported ? nil : "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))"
        if let unsupportedMessage {
            exploitStatus = .unsupported(unsupportedMessage)
            return
        }

        let applicable = KernelExploit.isApplicable(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
        guard applicable else { return }

        refreshKernelExploitStatus()
        maybeAutoRunKernelExploit()
    }

    private func maybeAutoRunKernelExploit() {
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed,
              !autoRunAttempted else { return }
        autoRunAttempted = true
        log("app: starting kernel exploit automatically")
        runKernelExploitIfNeeded()
    }

    private func refreshKernelExploitStatus() {
        guard !kernelExploitRunning else { return }

        if KernelExploit.requiresSandboxEscape {
            if KernelExploit.hasSandboxAccess() {
                if !exploitStatus.isSuccess {
                    exploitStatus = .success(method: "kexploit")
                    log("app: existing sandbox access is still active; skipping kernel exploit")
                }
                warmWQIdentityIfPossible()
            } else if exploitStatus.isSuccess {
                exploitStatus = .notStarted
                log("app: sandbox access is no longer active")
            }
        }
    }

    /// Loads WQFiles' LaunchServices name/container database as soon as the
    /// sandbox escape is active. Patches resolve a bundle ID to its container
    /// through that database, so warming it here removes the dependency on the
    /// Files tab having run its first scan after a cold start. This reloads a
    /// remembered store only: it does not enumerate containers or ask for a
    /// full scan. `ContainerStore.resolveAppContainerPath` still retries it on
    /// demand if the warm-up could not run.
    private func warmWQIdentityIfPossible() {
        guard #available(iOS 26.0, *) else { return }
        guard KernelExploit.hasSandboxAccess() else { return }
        guard wq_worse_query_available() else { return }
        guard !wqIdentityWarmUpStarted else { return }
        wqIdentityWarmUpStarted = true
        DispatchQueue.global(qos: .utility).async {
            wq_display_names_reset_miss()
            wq_load_display_names()
            log("app: WQ identity warm-up loaded=\(wq_display_names_loaded())")
        }
    }

    func runKernelExploitIfNeeded() {
        refreshKernelExploitStatus()
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed else { return }
        kernelExploitRunning = true
        exploitStatus = .notStarted
        log("app: running kernel exploit on background...")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = KernelExploit.run()
            DispatchQueue.main.async {
                self.kernelExploitRunning = false
                if ok {
                    self.exploitStatus = .success(method: "kexploit")
                    if KernelExploit.requiresSandboxEscape {
                        log("app: kernel exploit success - sandbox access verified")
                    } else {
                        log("app: kernel exploit success - kernel access active")
                    }
                    self.warmWQIdentityIfPossible()
                } else {
                    self.exploitStatus = .failed(method: "kexploit", code: -1)
                    log("app: kernel exploit failed - relaunch the app before retrying")
                }
            }
        }
    }
}

private struct FilesPreloadGateView: View {
    @Binding var isReady: Bool
    @State private var progress: Double = 0.15

    var body: some View {
        ZStack {
            AppTheme.pageBackground.ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                AppLogo(size: 72)
                Text("VINI")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(AppTheme.accent)
                    .frame(maxWidth: 260)
                Text("Cargando archivos…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(24)

            // Mount Files browser hidden so it performs its normal scan.
            HiddenFilesPreloader()
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("WQAppsScanDidFinish"))) { _ in
            finish()
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.8)) { progress = 0.7 }
        }
        .task {
            // Safety fallback: don't block forever if no finish notification arrives.
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            finish()
        }
    }

    private func finish() {
        guard !isReady else { return }
        progress = 1
        withAnimation(.easeOut(duration: 0.25)) {
            isReady = true
        }
    }
}

private struct HiddenFilesPreloader: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        WQIntegratedMakeAppsBrowser()
    }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
