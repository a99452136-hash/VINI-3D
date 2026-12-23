// Configuracion central del proyecto.
// Cambia aqui rutas, versiones, textos de exportacion y nombres de archivo.

/** Campos que forman una seleccion, en el orden en que se muestran. */
export const FIELDS = ['hair', 'top', 'bottom', 'shoes', 'mask', 'face', 'action'];

/** Campos que el visor 3D compone (el orden importa para el render). */
export const PREVIEW_FIELDS = ['face', 'hair', 'top', 'bottom', 'shoes', 'mask'];

/** Versiones de juego soportadas. El valor debe coincidir con las claves de los datos. */
export const VERSIONS = {
  'android-normal': { label: 'Android · FF normal', os: 'android', max: false },
  'android-max': { label: 'Android · FF MAX', os: 'android', max: true },
  'ios-normal': { label: 'iOS · FF normal', os: 'ios', max: false },
  'ios-max': { label: 'iOS · FF MAX', os: 'ios', max: true },
};
export const VERSION_KEYS = Object.keys(VERSIONS);

/** Etiquetas de las categorias (se usan en el resumen de la seleccion). */
export const CATEGORY_LABELS = {
  hair: 'Cabello',
  top: 'Camiseta',
  bottom: 'Pantalón',
  shoes: 'Calzado',
  mask: 'Máscara',
  face: 'Rostro',
  action: 'Acción',
};

/** Recursos de datos. `bytes` es el total descargado (comprimido) que se usa para el progreso. */
export const PAYLOADS = {
  wardrobe: {
    urls: ['./data/wardrobe-b6178fca57b6.gz'],
    bytes: 5789396,
  },
  export: {
    // Payload filtrado a iOS (normal/max) para reducir peso. Revertible: restaurar bins originales y bytes.
    urls: ['./data/export-ios-f5626d75adfe.bin'],
    bytes: 24516654,
  },
};

/** Runtime 3D (Three.js + render + VFX) y worker que genera los ZIP. */
export const VIEWER_RUNTIME = './vendor/wardrobe-preview.js';
export const EXPORT_WORKER_URL = './workers/export-worker.js';

/** Variantes que se generan con "Crear 4 versiones": [version, nombre interno, etiqueta]. */
export const EXPORT_VARIANTS = [
  ['android-normal', 'Android_FF_NORMAL.zip', 'Android · FF normal'],
  ['android-max', 'Android_FF_MAX.zip', 'Android · FF MAX'],
  ['ios-normal', 'iOS_FF_NORMAL.zip', 'iOS · FF normal'],
  ['ios-max', 'iOS_FF_MAX.zip', 'iOS · FF MAX'],
];

/**
 * Nombres de los archivos descargados. Se dejaron neutrales (sin marcas ni enlaces);
 * el contenido interno de cada ZIP es el mismo que genera el worker.
 *
 * Nombres originales del sitio (para restaurarlos solo hay que cambiarlos aqui):
 *   prefijos: 'CanhiOSCrack MOD Android FF Thuong', 'CanhiOSCrack MOD Android FF MAX',
 *             'CanhiOSCrack MOD iOS FF Thuong', 'CanhiOSCrack MOD iOS FF MAX'
 *   bundle:   'CanhiOSCrack MOD 4 PHIEN BAN.zip'
 * El sitio original ademas agregaba 'CanhiOSCrack MOD.TXT' al ZIP cuando la seleccion
 * era la de fabrica (no pasa por el worker); esta version ya no lo agrega.
 */
export const EXPORT_NAMING = {
  prefixes: {
    'android-normal': 'Mod Android FF Normal',
    'android-max': 'Mod Android FF MAX',
    'ios-normal': 'Mod iOS FF Normal',
    'ios-max': 'Mod iOS FF MAX',
  },
  bundleFile: 'Mod 4 versiones.zip',
};

/**
 * Acción posterior a una exportación exitosa.
 * - mode: 'share' abre la hoja de compartir de iOS/Android cuando está disponible
 *         (ideal para "Guardar en Archivos"); si no, descarga normal.
 *         'redirect' abre la URL/ruta indicada.
 *         'none' solo descarga.
 * - url: destino para 'redirect' (o deep link). Ej.: 'shortcuts://run-shortcut?name=MiAtajo'
 */
export const POST_EXPORT = {
  mode: 'share',
  url: '',
};

/**
 * Modo app embebida (VINI-IPA / WKWebView).
 * Cuando está activo, "Aplicar" genera el mod y lo envía al puente nativo,
 * que lo aplica con motor 3105. "Restaurar" pide al puente revertir el parche.
 */
export const APP_MODE = {
  enabled: false,
  channel: 'wardrobeMod',
  targets: {
    'ios-normal': {
      bundleID: 'com.dts.freefireth',
      relativePath:
        'Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/optionalab_avatar_66.1GZrX1l5Sm~2FgqXYqB7dDyULWdn4~3D',
    },
    'ios-max': {
      bundleID: 'com.dts.freefiremax',
      relativePath:
        'Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/optionalab_avatar_66.PB9xjBkeW6coem1hSCiGvokg7O8~3D',
    },
  },
};
