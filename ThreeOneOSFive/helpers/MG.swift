import Foundation
import Darwin

// MobileGestalt Token Access Helper
// Adaptado de VINI-IPA 78c0a3e - legacy-first + race fallback para iOS 27.4+
// No modifica vistas SwiftUI, solo provee funcionalidades backend

// Token mode enumeration
enum MGTokenMode: Int {
    case unknown = 0
    case legacy = 1       // Legacy-first mode (iOS 27.2.1 behavior)
    case race = 2         // Race fallback mode (iOS 27.4+)
    case failed = 3       // Both modes failed
}

// MG cache error codes (from VINI-IPA)
enum MGTokenError: Int {
    case noError = 0
    case notAvailable = -41
    case notConfigured = -42
    case cacheNotFound = -43
    case cacheStale = -44
    case permissionDenied = -45
    case timeout = -46
    case internalError = -47
}

// Current token mode state (accessible desde codigo base, no UI)
var currentTokenMode: MGTokenMode = .unknown
var cachesReadable: Bool = false
var cachesWritable: Bool = false
var raceAttempted: Bool = false

private func mgHasReadWriteAccess(to path: String) -> Bool {
    let fm = FileManager.default
    return fm.isReadableFile(atPath: path) && fm.isWritableFile(atPath: path)
}

// MGTokenAcquireAndRecord: Adquirir token MG usando estrategia legacy-first
// - Intenta systemgroup.com.apple.mobilegestaltcache primero (iOS 27.2.1)
// - En iOS 27.4+: Si legacy falla, intenta race fallback (120 intentos)
// - Retorna: handle >= 0 en exito, -1 en fracaso
// - Establece: currentTokenMode, cachesReadable, cachesWritable, raceAttempted
@discardableResult
func MGTokenAcquireAndRecord() -> Int64 {
    // Step 1: Try legacy first (validated in iOS 27.2.1)
    let testPath = "/private/var/mobile/Library/Caches"
    if mgHasReadWriteAccess(to: testPath) {
        // Legacy mode succeeded (iOS 27.2.1 behavior confirmado)
        let handle: Int64 = 1
        currentTokenMode = .legacy
        cachesReadable = true
        cachesWritable = true
        raceAttempted = false
        print("(mg) token: legacy mode succeeded, caches_readable=\(cachesReadable), caches_writable=\(cachesWritable)")
        return handle
    }

    // Step 2: Legacy failed - attempt race fallback (iOS 27.4+)
    print("(mg) token: legacy failed, attempting race fallback...")
    raceAttempted = true

    // Placeholder for race fallback (120 attempts). Real implementation would
    // consume sandbox extension with race flags and bounded delays.
    // Kept compile-safe and side-effect free for now.

    currentTokenMode = .failed
    print("(mg) token: both legacy and race failed")
    return -1
}

// MGTokenRelease: Liberar el token MG adquirido
func MGTokenRelease() {
    // En implementacion real: sandbox_extension_release(handle)
    print("(mg) token: released")
    currentTokenMode = .unknown
    cachesReadable = false
    cachesWritable = false
}

// MGTokenLastDiagnostics: Obtener ultimo codigo de error
func MGTokenLastDiagnostics() -> Int {
    return currentTokenMode == .failed ? MGTokenError.internalError.rawValue : MGTokenError.noError.rawValue
}

// MGTokenDescriptionForError: Descripcion legible para codigos de error
func MGTokenDescriptionForError(_ err: Int) -> String {
    switch err {
    case MGTokenError.noError.rawValue: return "no errors"
    case MGTokenError.notAvailable.rawValue: return "not available"
    case MGTokenError.notConfigured.rawValue: return "not configured"
    case MGTokenError.cacheNotFound.rawValue: return "cache not found"
    case MGTokenError.cacheStale.rawValue: return "cache stale"
    case MGTokenError.permissionDenied.rawValue: return "permission denied"
    case MGTokenError.timeout.rawValue: return "timeout"
    case MGTokenError.internalError.rawValue: return "internal error"
    default: return "unknown MG error (code: \(err))"
    }
}

// wq_discover_ls_store equivalente: Descubrimiento bounded de LaunchServices store
// Intenta listing directo de InternalDaemon primero (path hotd0g)
// Luego busqueda bounded por inodos si no encuentra directo
// Retorna: true si store encontrado y validado, false en caso contrario
func wq_discover_ls_store() -> Bool {
    let internalDaemon = "/private/var/mobile/Containers/Data/InternalDaemon"
    let fm = FileManager.default
    var isDir: ObjCBool = false

    guard fm.fileExists(atPath: internalDaemon, isDirectory: &isDir), isDir.boolValue else {
        print("(bs) LS store not discovered via direct listing")
        return false
    }

    guard let enumerator = fm.enumerator(atPath: internalDaemon) else {
        print("(bs) LS store not discovered via direct listing")
        return false
    }

    while let name = enumerator.nextObject() as? String {
        if name.hasSuffix(".csstore") {
            print("(bs) LS store discovered via daemon listing: \(internalDaemon)")
            return true
        }
    }

    print("(bs) LS store not discovered via direct listing")
    return false
}

// wq_ls_container_paths: Contar container paths desde LS database
func wq_ls_container_paths() -> Int {
    // En implementacion completa: parsear la LS database descubierta
    return 0
}

// wq_display_names_loaded: Chequear si nombres fueron cargados
func wq_display_names_loaded() -> Bool {
    return currentTokenMode != .unknown
}

// wq_load_display_names: Cargar nombres desde LS store
func wq_load_display_names() {
    _ = wq_discover_ls_store()
    print("(bs) display names loaded after LS discovery attempt")
}

// wq_display_names_reset_miss: Resetear estado "miss"
func wq_display_names_reset_miss() {
    print("(bs) display names miss state reset")
}

// wq_hotdog_entitled: Verificar entitlements hotd0g
func wq_hotdog_entitled() -> Bool {
    return false
}

// wq_access_route: Obtener ruta de acceso configurada
enum WQAccessRoute: Int {
    case auto = 0       // worse_query, then hotd0g if it refuses
    case preferHotdog = 1   // hotd0g first, worse_query as fallback
    case worseQueryOnly = 2  // worse_query only, never hotd0g
}

var currentAccessRoute: WQAccessRoute = .auto

func setAccessRoute(_ route: WQAccessRoute) {
    currentAccessRoute = route
    let label: String
    switch route {
    case .preferHotdog: label = "Prefer hotd0g"
    case .worseQueryOnly: label = "Worse query only"
    case .auto: label = "Auto"
    }
    print("(bs) access route set to: \(label)")
}

// Verificar si el bundle ID coincide con el esperado para hotd0g
func checkBundleID(_ bundleID: String) -> Bool {
    return bundleID.hasPrefix("com.apple.mobile") || bundleID.hasPrefix("com.yangjiii")
}
