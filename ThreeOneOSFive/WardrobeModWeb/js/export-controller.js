// Controlador de UI para la exportacion: modal de progreso, cancelacion,
// descarga/compartición del ZIP y mensajes de estado. La logica pesada vive en export-service.js.

import { POST_EXPORT, APP_MODE } from './config.js';
import { createExportService } from './export-service.js';

const nextFrame = () => new Promise((resolve) => requestAnimationFrame(resolve));
const CANCEL_MESSAGE = 'Creación de archivo cancelada';

/**
 * @param {object} deps
 * @param {() => object} deps.getAssets
 * @param {() => object} deps.getSelection
 * @param {() => string} deps.getVersion
 * @param {(exporting: boolean) => void} deps.setExporting
 * @param {(text: string, isError?: boolean) => void} deps.setStatus
 */
export function createExportController({ getAssets, getSelection, getVersion, setExporting, setStatus }) {
  const service = createExportService({ getAssets });

  const el = {
    progress: document.getElementById('mod-progress'),
    bar: document.getElementById('mod-progress-bar'),
    percent: document.getElementById('mod-progress-percent'),
    step: document.getElementById('mod-progress-step'),
    cancel: document.getElementById('mod-cancel'),
  };

  const appMode = !!window.__WARDROBE_APP_MODE__;
  const bridge = window.__WARDROBE_NATIVE_BRIDGE__ || null;
  let applied = !!window.__WARDROBE_INITIAL_APPLIED__;
  window.__WARDROBE_APPLIED__ = applied;

  let busy = false;
  let finishing = false;
  let abortController = null;

  function setProgress(percent, text) {
    const value = Math.max(Number(el.bar.value) || 0, Math.min(100, Math.floor(percent)));
    el.bar.value = value;
    el.percent.textContent = value + '%';
    if (text !== undefined) el.step.textContent = text;
  }

  function downloadBlob(blob, name) {
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = name;
    link.style.display = 'none';
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 60000);
  }

  async function deliverFile(bytes, name) {
    const blob = bytes instanceof Blob ? bytes : new Blob([bytes], { type: 'application/zip' });
    const mode = POST_EXPORT?.mode || 'share';

    if (mode === 'share') {
      const file = new File([blob], name, { type: 'application/zip' });
      const canShareFiles =
        typeof navigator.canShare === 'function' && navigator.canShare({ files: [file] }) && typeof navigator.share === 'function';
      if (canShareFiles) {
        try {
          await navigator.share({ files: [file], title: name });
          return 'shared';
        } catch (error) {
          // Si el usuario cancela la hoja de compartir, no forzamos descarga duplicada.
          if (error?.name === 'AbortError') return 'shared-cancelled';
          // Si falla por otro motivo, seguimos con descarga normal.
        }
      }
      downloadBlob(blob, name);
      return 'downloaded';
    }

    if (mode === 'redirect') {
      downloadBlob(blob, name);
      const target = (POST_EXPORT?.url || '').trim();
      if (target) {
        setTimeout(() => {
          window.location.href = target;
        }, 350);
      }
      return 'redirected';
    }

    downloadBlob(blob, name);
    return 'downloaded';
  }

  el.cancel.addEventListener('click', () => {
    if (!busy || finishing) return;
    abortController?.abort();
    service.cancel();
  });

  // ── Puente nativo (modo app iOS) ───────────────────────────────────────────

  function postToNative(message) {
    if (!bridge) throw new Error('Puente nativo no disponible.');
    bridge.postMessage(message);
  }

  function waitForNativeResult(type) {
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        window.removeEventListener('wardrobe-native-result', handler);
        reject(new Error('No hubo respuesta de la app.'));
      }, 120000);
      function handler(event) {
        const detail = event.detail || {};
        if (detail.type !== type) return;
        clearTimeout(timeout);
        window.removeEventListener('wardrobe-native-result', handler);
        if (detail.ok) resolve(detail);
        else reject(new Error(detail.message || detail.error || 'La operación falló.'));
      }
      window.addEventListener('wardrobe-native-result', handler);
    });
  }

  function bytesToBase64(bytes) {
    let binary = '';
    const chunk = 0x8000;
    for (let i = 0; i < bytes.length; i += chunk) {
      binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
    }
    return btoa(binary);
  }

  function extractBundleEntry(zipBytes, version) {
    const unzipped = window.fflate.unzipSync(zipBytes);
    const entries = Object.entries(unzipped).filter(
      ([name]) => !name.endsWith('/') && !/\.txt$/i.test(name),
    );
    const expected = APP_MODE.targets?.[version]?.relativePath.split('/').pop();
    const match = entries.find(([name]) => name.split('/').pop() === expected);
    const chosen = match || entries[0];
    if (!chosen) throw new Error('No se encontró el archivo del mod dentro del paquete.');
    return { name: chosen[0], bytes: chosen[1] };
  }

  function targetForVersion(version) {
    const target = APP_MODE.targets?.[version];
    if (!target?.bundleID || !target?.relativePath) {
      throw new Error('No hay ruta configurada para esta versión. Elige iOS · FF normal o iOS · FF MAX.');
    }
    return target;
  }

  async function runApply() {
    if (busy) return;
    busy = true;
    finishing = false;
    abortController = new AbortController();
    const { signal } = abortController;
    const selection = getSelection();
    const version = getVersion();
    const target = targetForVersion(version);

    el.progress.hidden = false;
    el.cancel.disabled = false;
    el.bar.value = 0;
    el.percent.textContent = '0%';
    setProgress(0, 'Preparando los datos…');
    setExporting(true);

    let finalStatus;

    try {
      await service.ensurePayload((p) => setProgress(2 + p * 0.18, 'Cargando datos del MOD… ' + p + '%'), signal);
      if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');
      await nextFrame();
      if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');

      setProgress(20, 'Generando el mod…');
      const zipBytes = await service.exportSelection(selection, version, (p) => {
        setProgress(20 + p * 0.65, 'Combinando las prendas… ' + p + '%');
        setStatus('Generando el archivo del mod para aplicar.');
      });
      if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');

      finishing = true;
      el.cancel.disabled = true;
      setProgress(90, 'Aplicando el mod…');

      const entry = extractBundleEntry(zipBytes, version);
      const dataBase64 = bytesToBase64(entry.bytes);
      postToNative({
        action: 'apply',
        version,
        bundleID: target.bundleID,
        relativePath: target.relativePath,
        fileName: entry.name.split('/').pop() || 'mod.bundle',
        dataBase64,
      });
      const result = await waitForNativeResult('apply');
      applied = true;
      window.__WARDROBE_APPLIED__ = true;
      finalStatus = { text: result.message || 'Mod aplicado correctamente.' };
    } catch (error) {
      if (error?.name === 'AbortError') {
        finalStatus = { text: 'Creación de archivo cancelada.' };
      } else {
        finalStatus = { text: 'No se pudo aplicar el mod: ' + (error?.message || String(error)), error: true };
      }
    } finally {
      el.progress.hidden = true;
      setExporting(false);
      busy = false;
      finishing = false;
      abortController = null;
      if (finalStatus) setStatus(finalStatus.text, !!finalStatus.error);
      window.dispatchEvent(new CustomEvent('wardrobe-apply-state', { detail: { applied } }));
    }
  }

  async function runRestore() {
    if (busy) return;
    busy = true;
    setExporting(true);
    setStatus('Restaurando mod…');

    let finalStatus;

    try {
      postToNative({ action: 'restore', version: getVersion() });
      const result = await waitForNativeResult('restore');
      applied = false;
      window.__WARDROBE_APPLIED__ = false;
      finalStatus = { text: result.message || 'Mod restaurado correctamente.' };
    } catch (error) {
      finalStatus = { text: 'No se pudo restaurar: ' + (error?.message || String(error)), error: true };
    } finally {
      setExporting(false);
      busy = false;
      if (finalStatus) setStatus(finalStatus.text, !!finalStatus.error);
      window.dispatchEvent(new CustomEvent('wardrobe-apply-state', { detail: { applied } }));
    }
  }

  /**
   * @param {'single'|'all'|'force-apply'} kind
   */
  async function run(kind) {
    if (busy) return;
    if (appMode) {
      if (applied && kind !== 'force-apply') return runRestore();
      return runApply();
    }
    busy = true;
    finishing = false;
    abortController = new AbortController();
    const { signal } = abortController;

    const selection = getSelection();
    const version = getVersion();

    el.progress.hidden = false;
    el.cancel.disabled = false;
    el.bar.value = 0;
    el.percent.textContent = '0%';
    el.step.textContent = 'Preparando los datos…';
    setProgress(0, 'Preparando los datos…');
    setExporting(true);

    let finalStatus;

    try {
      await service.ensurePayload((p) => setProgress(2 + p * 0.18, 'Cargando datos del MOD… ' + p + '%'), signal);
      if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');
      await nextFrame();
      if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');

      if (kind === 'all') {
        setProgress(20, 'Generando las 4 versiones…');
        const files = await service.exportAll(selection, (p, label) => {
          setProgress(20 + p * 0.7, 'Creando ' + label + '…');
          setStatus('Creando ' + label + ' a partir del conjunto seleccionado.');
        });
        if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');

        finishing = true;
        el.cancel.disabled = true;
        setProgress(95, 'Finalizando el archivo…');
        const bundle = service.buildAllVersionsBundle(files);
        const delivered = await deliverFile(bundle.bytes, bundle.name);
        finalStatus = {
          text:
            delivered === 'shared'
              ? 'ZIP con las 4 versiones listo para guardar o compartir.'
              : delivered === 'shared-cancelled'
                ? 'Se canceló el uso compartido. Puedes volver a exportar cuando quieras.'
                : 'Se creó el ZIP con las 4 versiones.',
        };
      } else {
        setProgress(20, 'Creando el MOD…');
        const bytes = await service.exportSelection(selection, version, (p) => {
          setProgress(20 + p * 0.7, 'Combinando las prendas… ' + p + '%');
          setStatus('Creando el archivo con las prendas y la versión seleccionadas.');
        });
        if (signal.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');

        finishing = true;
        el.cancel.disabled = true;
        setProgress(95, 'Finalizando el archivo…');
        const packaged = service.packageDownload(bytes, version);
        const delivered = await deliverFile(packaged.bytes, packaged.name);
        finalStatus = {
          text:
            delivered === 'shared'
              ? 'ZIP listo para guardar o compartir.'
              : delivered === 'shared-cancelled'
                ? 'Se canceló el uso compartido. Puedes volver a exportar cuando quieras.'
                : 'Se descargó el ZIP de la selección actual.',
        };
      }
    } catch (error) {
      if (error?.name === 'AbortError') {
        finalStatus = { text: 'Creación de archivo cancelada.' };
      } else {
        const prefix = kind === 'all' ? 'No se pudieron crear las 4 versiones: ' : 'No se pudo crear el archivo: ';
        finalStatus = { text: prefix + (error?.message || String(error)), error: true };
      }
    } finally {
      el.progress.hidden = true;
      // setExporting(false) vuelve a llamar a update(), que restaura el estado
      // por defecto; por eso el mensaje final se aplica despues.
      setExporting(false);
      busy = false;
      finishing = false;
      abortController = null;
      if (finalStatus) setStatus(finalStatus.text, !!finalStatus.error);
    }
  }

  window.__wardrobeSetApplied = (value) => {
    applied = !!value;
    window.__WARDROBE_APPLIED__ = applied;
    window.dispatchEvent(new CustomEvent('wardrobe-apply-state', { detail: { applied, source: 'native' } }));
  };

  return { run, isApplied: () => applied };
}
