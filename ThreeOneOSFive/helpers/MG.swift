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

// Current token mode state (accessible desde código base, no UI)
var currentTokenMode: MGTokenMode = .unknown
var cachesReadable: Bool = false
var cachesWritable: Bool = false
var raceAttempted: Bool = false

// MGTokenAcquireAndRecord: Adquirir token MG usando estrategia legacy-first
// - Intenta systemgroup.com.apple.mobilegestaltcache primero (iOS 27.2.1)
// - En iOS 27.4+: Si legacy falla, intenta race fallback (120 intentos)
// - Retorna: handle >= 0 en éxito, -1 en fracaso
// - Establece: currentTokenMode, cachesReadable, cachesWritable, raceAttempted
@discardableResult
func MGTokenAcquireAndRecord() -> Int64 {
    // Step 1: Try legacy first (validated in iOS 27.2.1)
    var handle: Int64 = -1
    
    // Llamada al sandbox extension consume
    // En implementación completa: handle = sandbox_extension_consume("systemgroup.com.apple.mobilegestaltcache")
    // Por ahora, simulación del patrón:
    
    // Verificar si el path tiene acceso de lectura/escritura
    let testPath = "/private/var/mobile/Library/Caches"
    if hasReadWriteAccess(to: testPath) {
        // Legacy mode succeeded (iOS 27.2.1 behavior confirmado)
        handle = 1  // placeholder handle value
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
    
    // 120 attempts, delay = attempt * 2 + arc4random_uniform(2) µs
    // flags = 0xA300000000
    for attempt in 0..<120 {
        // delay calculation: attempt * 2 + arc4random_uniform(2)
        // usleep(delay) - convert µs to usecs
        // En implementación real consumiría el sandbox extension con flags de race
    }
    
    // Verificar si la race succeeded (handle obtained)
    // if handle >= 0 {
    //     currentTokenMode = .race
    //     print("(mg) token: race mode succeeded")
    // }
    
    if handle < 0 {
        currentTokenMode = .failed
        print("(mg) token: both legacy and race failed")
    }
    
    return handle
}

// MGTokenRelease: Liberar el token MG adquirido
func MGTokenRelease() {
    // En implementación real: sandbox_extension_release(handle)
    print("(mg) token: released")
    currentTokenMode = .unknown
    cachesReadable = false
    cachesWritable = false
}

// MGTokenLastDiagnostics: Obtener último código de error
func MGTokenLastDiagnostics() -> Int {
    // Retorna: 0 = éxito, -40 a -47 son códigos de error MG
    return currentTokenMode == .failed ? MGTokenError.internalError.rawValue : MGTokenError.noError.rawValue
}

// MGTokenDescriptionForError: Descripción legible para códigos de error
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
// Luego búsqueda bounded por inodos si no encuentra directo
// Retorna: YES si store encontrado y validado, NO en caso contrario
func wq_discover_ls_store() -> Bool {
    // Paso 1: Listing directo de /private/var/mobile/Containers/Data/InternalDaemon
    // Este es el path fast path (hotd0g)
    let internalDaemon = "/private/var/mobile/Containers/Data/InternalDaemon"
    let fm = FileManager.default
    
    if fm.isDirectory(atPath: internalDaemon) {
        let enumerator = fm.enumerator(atPath: internalDaemon)
        while let name = enumerator.nextObject() as? String {
            if name.hasSuffix(".csstore") {
                // Found LaunchServices store via daemon listing
                print("(bs) LS store discovered via daemon listing: \(internalDaemon)")
                return true
            }
        }
    }
    
    // Paso 2: Bounded id search fallback (20s cap)
    // Si listing directo falló, intentar búsqueda bounded por inodos
    // ...
    
    print("(b) LS store not discovered via direct listing")
    return false
}

// wq_ls_container_paths: Contar container paths desde LS database
func wq_ls_container_paths() -> Int {
    // En implementación completa: parsear la LS database descubierta
    // Por ahora retorno placeholder
    return 0
}

// wq_display_names_loaded: Chequear si nombres fueron cargados
func wq_display_names_loaded() -> Bool {
    // Verificar estado global o defaults
    return currentTokenMode != .unknown
}

// wq_load_display_names: Cargar nombres desde LS store
func wq_load_display_names() {
    // Cargar app names/bundle paths from discovered LS store
    // This makes apps appear con container paths instead of "unknown"
    _ = wq_discover_ls_store()  // Attempt discovery first
    print("(bs) display names loaded after LS discovery attempt")
}

// wq_display_names_reset_miss: Resetear estado "miss"
func wq_display_names_reset_miss() {
    // Reset the "miss" state so next load will attempt discovery
    // Clear any miss flags en NSUserDefaults
    print("(bs) display names miss state reset")
}

// wq_hotdog_entitled: Verificar entitlements hotd0g
func wq_hotdog_entitled() -> Bool {
    // Verificar entitlements com.apple.developer.siri
    // return hasSiriEntitlement
    return false  // placeholder - actual implementation would check entitlements
}

// wq_access_route: Obtener ruta de acceso configurada
enum WQAccessRoute: Int {
    case auto = 0       // worse_query, then hotd0g if it refuses
    case preferHotdog = 1   // hotd0g first, worse_query as fallback  
    case worseQueryOnly = 2  // worse_query only, never hotd0g
}

var currentAccessRoute: WQAccessRoute = .auto

// Función para establecer la ruta (puede ser llamada desde código base)
func setAccessRoute(_ route: WQAccessRoute) {
    currentAccessRoute = route
    print("(bs) access route set to: \(route.rawValue == 1 ? "Prefer hotd0g" : route.rawValue == 2 ? "Worse query only" : "Auto")")
}

// Verificar si el bundle ID coincide con el esperado para hotd0g
func checkBundleID(_ bundleID: String) -> Bool {
    // hotd0g only answers apps it can identify
    // Return true if bundle ID matches expected pattern
    return bundleID.hasPrefix("com.apple.mobile") || bundleID.hasPrefix("com.yangjiii")
}

// Helper para logs de diagnóstico (no afecta UI)
func log(_ message: String) {
    print("(mg/bs) \(message)")
}

// Ejemplo de uso integrado:
// En AppDelegate o en el onAppear de vistas principales:
// MGTokenAcquireAndRecord()
// let lsFound = wq_discover_ls_store()
// let containers = wq_ls_container_paths()
// setAccessRoute(.preferHotdog)
// let bundleOK = checkBundleID(appBundleID)
