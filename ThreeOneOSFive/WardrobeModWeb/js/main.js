// Punto de entrada: carga los datos del guardarropa y arranca UI, exportacion y visor 3D.

import { PAYLOADS, VERSION_KEYS } from './config.js';
import { loadPayload } from './data-loader.js';
import { initWardrobe } from './wardrobe.js';
import { initItemPicker } from './item-picker.js';
import { createExportController } from './export-controller.js';
import { initViewer } from './viewer.js';
import { APP_MODE } from './config.js';

const $ = (id) => document.getElementById(id);

function showBootError(error) {
  console.error(error);
  const message = $('preview-message');
  if (!message) return;
  message.textContent = 'No se pudieron cargar las prendas: ' + (error?.message || String(error));
  message.classList.remove('hidden');
}

async function boot() {
  // Modo app embebida (Swift/WKWebView): activa puente nativo.
  const nativeBridge = window.webkit?.messageHandlers?.[APP_MODE.channel];
  window.__WARDROBE_APP_MODE__ = APP_MODE.enabled || !!nativeBridge;
  window.__WARDROBE_NATIVE_BRIDGE__ = nativeBridge || null;
  document.body.classList.toggle('app-mode', !!window.__WARDROBE_APP_MODE__);
  window.__WARDROBE_APPLIED__ = !!window.__WARDROBE_INITIAL_APPLIED__;

  // Version recordada entre visitas. En modo app solo se ofrecen versiones iOS con ruta nativa.
  let savedVersion = null;
  try {
    savedVersion = localStorage.getItem('alok-current-version');
  } catch {
    /* almacenamiento no disponible */
  }
  const allowedVersions = window.__WARDROBE_APP_MODE__
    ? VERSION_KEYS.filter((key) => APP_MODE.targets?.[key])
    : VERSION_KEYS;
  window.currentAlokVersion = allowedVersions.includes(savedVersion) ? savedVersion : allowedVersions[0];
  const versionSelect = $('version');
  if (versionSelect && window.__WARDROBE_APP_MODE__) {
    [...versionSelect.options].forEach((option) => {
      if (!allowedVersions.includes(option.value)) option.remove();
    });
  }
  versionSelect.value = window.currentAlokVersion;

  // 1. Datos del guardarropa (catalogo, mallas, texturas, previews...).
  const { urls, bytes } = PAYLOADS.wardrobe;
  const assets = await loadPayload(urls, bytes, {
    onProgress: (percent) => {
      const message = $('preview-message');
      if (message) message.textContent = 'Cargando prendas… ' + percent + '%';
    },
  });

  // 2. UI + estado + exportacion.
  let exportController = null;
  const wardrobe = initWardrobe({
    assets,
    onExport: () => exportController?.run('single'),
    onExportAll: () => exportController?.run('all'),
  });
  exportController = createExportController({
    getAssets: () => wardrobe.api.assets,
    getSelection: () => wardrobe.api.selection(),
    getVersion: () => wardrobe.api.getVersion(),
    setExporting: wardrobe.setExporting,
    setStatus: wardrobe.setStatus,
  });
  initItemPicker();

  // 3. Visor 3D (necesita window.alokWardrobe ya creado).
  try {
    await initViewer();
  } catch (error) {
    // La UI y la exportacion siguen funcionando aunque el runtime 3D no cargue.
    console.error(error);
    const message = $('preview-message');
    if (message) {
      message.textContent = 'No se pudo abrir el visor 3D.';
      message.classList.remove('hidden');
    }
  }
}

boot().catch(showBootError);
