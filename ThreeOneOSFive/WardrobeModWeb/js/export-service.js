// Servicio de exportacion: carga el payload de exportacion, prepara los parches
// de la seleccion, delega el empaquetado binario al worker y nombra los ZIP.
//
// El worker (workers/export-worker.js) es el unico modulo que conserva codigo
// minificado: contiene el empaquetado LZMA/ZIP y el parcheo de recursos del
// juego. Esta capa lo trata como una caja negra con mensajes {id, ...}.

import { EXPORT_NAMING, EXPORT_VARIANTS, EXPORT_WORKER_URL, PAYLOADS } from './config.js';
import { loadPayload } from './data-loader.js';
import { localizedItemName } from './item-names.es.js';

const RECENT_LIMIT = 4;
const LAST_CODE_KEY = 'alok-last-export-code';

const ZIP_TO_VERSION = Object.fromEntries(EXPORT_VARIANTS.map(([version, zipName]) => [zipName, version]));

const CANCEL_MESSAGE = 'Creación de archivo cancelada';

const throwIfAborted = (signal) => {
  if (signal?.aborted) throw new DOMException(CANCEL_MESSAGE, 'AbortError');
};

// El worker vendorizado devuelve sus errores en vietnamita; se traducen los conocidos.
const WORKER_ERROR_PATTERNS = [
  [/^Không tìm thấy AudioClip (.+) trong bundle nền\.$/, (m) => `No se encontró el AudioClip ${m[1]} en el bundle base.`],
  [/^Không tìm thấy resource của AudioClip (.+)\.$/, (m) => `No se encontró el recurso del AudioClip ${m[1]}.`],
  [/^Dữ liệu món đã chọn chưa ghép được vào file nền\.$/, () => 'Los datos de la prenda seleccionada no se pudieron integrar en el archivo base.'],
  [/^Sai kích thước khối dữ liệu$/, () => 'Tamaño del bloque de datos incorrecto.'],
  [/^Kích thước dữ liệu nhân vật không khớp\.$/, () => 'El tamaño de los datos del personaje no coincide.'],
  [/^Bản phối vượt giới hạn file nền\. Hãy đổi một món hoặc hành động\.$/, () => 'La combinación supera el límite del archivo base. Cambia una prenda o la acción.'],
];

function translateWorkerError(message) {
  const text = String(message ?? '');
  for (const [pattern, translate] of WORKER_ERROR_PATTERNS) {
    const match = text.match(pattern);
    if (match) return translate(match);
  }
  return text || 'El empaquetador devolvió un error desconocido.';
}

/**
 * @param {{ getAssets: () => object }} deps
 */
export function createExportService({ getAssets }) {
  let payloadPromise = null;
  let workerSourcePromise = null;

  const workers = new Map(); // lane -> Worker
  const pending = new Map(); // requestId -> { resolve, reject, onProgress, worker }
  const recent = new Map(); // cacheKey -> Uint8Array (LRU)
  const running = new Map(); // cacheKey -> Promise<Uint8Array>
  const usedCodes = new Set();
  let nextRequestId = 0;
  let lastCode = readLastCode();

  function readLastCode() {
    try {
      return localStorage.getItem(LAST_CODE_KEY);
    } catch {
      return null;
    }
  }

  // ── Payload de exportacion (compressed + downloads) ─────────────────────────
  function ensurePayload(onProgress, signal) {
    if (!payloadPromise) {
      const { urls, bytes } = PAYLOADS.export;
      payloadPromise = loadPayload(urls, bytes, { onProgress, signal })
        .then((data) => {
          const assets = getAssets();
          assets.mixEngine.compressed = data.compressed;
          assets.downloads = data.downloads;
        })
        .catch((error) => {
          payloadPromise = null;
          throw error;
        });
    }
    return payloadPromise;
  }

  // ── Worker pool (se reutiliza un worker por carril: personaje + familia) ────
  function loadWorkerSource() {
    if (!workerSourcePromise) {
      workerSourcePromise = fetch(EXPORT_WORKER_URL)
        .then((response) => {
          if (!response.ok) throw new Error('No se pudo cargar el empaquetador (' + response.status + ').');
          return response.text();
        })
        .catch((error) => {
          workerSourcePromise = null;
          throw error;
        });
    }
    return workerSourcePromise;
  }

  async function getWorker(version, characterId) {
    const lane = characterId + '|' + (version.endsWith('-max') ? 1 : 0);
    if (workers.has(lane)) return workers.get(lane);

    const source = await loadWorkerSource();
    const url = URL.createObjectURL(new Blob([source], { type: 'application/javascript' }));
    const worker = new Worker(url);
    URL.revokeObjectURL(url);
    workers.set(lane, worker);

    worker.onmessage = (event) => {
      const message = event.data;
      const task = pending.get(message.id);
      if (!task) return;
      if (message.error) {
        pending.delete(message.id);
        task.reject(new Error(translateWorkerError(message.error)));
      } else if (message.result) {
        pending.delete(message.id);
        task.resolve(new Uint8Array(message.result));
      } else if (message.progress !== undefined) {
        task.onProgress?.(message.progress);
      }
    };

    worker.onerror = () => {
      for (const [requestId, task] of pending) {
        if (task.worker !== worker) continue;
        pending.delete(requestId);
        task.reject(new Error('El navegador no pudo ejecutar el empaquetador. Abre el proyecto en Chrome o Edge.'));
      }
      worker.terminate();
      workers.delete(lane);
    };

    return worker;
  }

  /** Detiene los workers y rechaza los trabajos en curso con AbortError. */
  function cancel() {
    for (const worker of workers.values()) worker.terminate();
    workers.clear();
    for (const task of pending.values()) task.reject(new DOMException(CANCEL_MESSAGE, 'AbortError'));
    pending.clear();
    running.clear();
  }

  // ── Exportar una seleccion para una version ────────────────────────────────
  async function exportSelection(selection, version, onProgress) {
    const assets = getAssets();
    const engine = assets.mixEngine;
    const voice = 'fish';

    // Si la voz no interviene y todo es "default", se devuelve el archivo original.
    if ((!assets.voiceProfile?.enabled || voice === 'alok') && Object.keys(selection).every((k) => assets.itemCatalog[k]?.[selection[k]]?.default)) {
      const original = assets.originals[version];
      if (!original || !assets.downloads?.[original.url]) {
        throw new Error('Falta el archivo original del personaje para esta versión.');
      }
      const binary = atob(assets.downloads[original.url]);
      const bytes = Uint8Array.from(binary, (char) => char.charCodeAt(0));
      onProgress?.(100);
      return bytes;
    }

    const sortedFields = Object.keys(selection).sort();
    const cacheKey =
      [assets.characterId || 'alok', voice, version, ...sortedFields.map((k) => assets.itemCatalog[k][selection[k]].id)].join('|');

    if (recent.has(cacheKey)) {
      const bytes = recent.get(cacheKey);
      recent.delete(cacheKey);
      recent.set(cacheKey, bytes);
      onProgress?.(100);
      return bytes;
    }
    if (running.has(cacheKey)) return running.get(cacheKey);

    // Recolecta los parches de cada prenda no-default.
    const patches = [];
    const objects = {};
    for (const field of Object.keys(selection)) {
      const item = assets.itemCatalog[field][selection[field]];
      if (item.default) continue;
      const patchKey = item.motionPatchByVersion?.[version] || item.patchByVersion?.[version];
      const refs = engine.patches[patchKey];
      if (!refs) throw new Error('Faltan los datos de ' + localizedItemName(item) + ' para la versión seleccionada.');
      patches.push(refs);
      for (const hash of Object.values(refs)) objects[hash] = engine.objects[hash];
    }

    // Base (bundle original) y sustitucion de bloques por los parches elegidos.
    const hair = assets.itemCatalog.hair[selection.hair];
    const useHairMotion = hair?.id === 'hair-dao-si-do' && !!hair.motionPatchByVersion?.[version];
    const baseSource = useHairMotion ? engine.hairMotionBases[version] : engine.bases[version];
    const base = { ...baseSource, compactCAB: assets.characterId === 'alok' };

    const chosen = {};
    for (const refs of patches) {
      for (const [partId, hash] of Object.entries(refs)) chosen[partId] = objects[hash];
    }

    const compressed = {};
    const blocks = [...base.fast.metadata, ...base.fast.resources, ...base.fast.blocks.map((block) => chosen[block.pid] || block)];
    for (const block of blocks) compressed[block.key] = engine.compressed[block.key];

    const result = (async () => {
      const requestId = ++nextRequestId;
      try {
        const worker = await getWorker(version, assets.characterId);
        return await new Promise((resolve, reject) => {
          pending.set(requestId, { resolve, reject, onProgress, worker });
          worker.postMessage({ id: requestId, base, objects, patches, version, compressed });
        });
      } catch (error) {
        pending.delete(requestId);
        throw error;
      }
    })()
      .then((bytes) => {
        recent.set(cacheKey, bytes);
        while (recent.size > RECENT_LIMIT) recent.delete(recent.keys().next().value);
        return bytes;
      })
      .finally(() => running.delete(cacheKey));

    running.set(cacheKey, result);
    return result;
  }

  // ── Exportar la misma seleccion para las 4 versiones ───────────────────────
  async function exportAll(selection, onProgress) {
    const assets = getAssets();
    const chosen = { ...selection };

    for (const [version] of EXPORT_VARIANTS) {
      for (const field of ['hair', 'top', 'bottom', 'shoes', 'mask', 'face', 'action']) {
        const item = assets.itemCatalog[field]?.[chosen[field]];
        if (!item || !assets.versionInventory[version]?.[field]?.includes(item.id)) {
          throw new Error('Las prendas seleccionadas no tienen datos para las 4 versiones.');
        }
        if (!item.default && !assets.mixEngine.patches[item.patchByVersion?.[version]]) {
          throw new Error('Faltan los datos de ' + localizedItemName(item) + ' para ' + version + '.');
        }
      }
    }

    const completed = new Array(EXPORT_VARIANTS.length).fill(0);
    const results = new Array(EXPORT_VARIANTS.length);
    const cores = Number(navigator.hardwareConcurrency) || 2;
    const memory = Number(navigator.deviceMemory) || 4;
    const lanes = cores >= 4 && memory >= 4 ? 2 : 1;
    let failed = false;

    const report = (index, percent) => {
      completed[index] = Math.max(completed[index], Math.min(100, Math.max(0, Number(percent) || 0)));
      const total = Math.floor(completed.reduce((sum, value) => sum + value, 0) / EXPORT_VARIANTS.length);
      onProgress?.(total, EXPORT_VARIANTS[index][2]);
    };

    const tasks = Array.from({ length: lanes }, async (_, lane) => {
      for (let index = lane; index < EXPORT_VARIANTS.length; index += lanes) {
        if (failed) return;
        const [version] = EXPORT_VARIANTS[index];
        report(index, 0);
        try {
          results[index] = await exportSelection(chosen, version, (percent) => report(index, percent));
          report(index, 100);
        } catch (error) {
          failed = true;
          throw error;
        }
      }
    });

    const settled = await Promise.allSettled(tasks);
    const failure = settled.find((entry) => entry.status === 'rejected');
    if (failure) throw failure.reason;
    return Object.fromEntries(EXPORT_VARIANTS.map(([, zipName], index) => [zipName, results[index]]));
  }

  // ── Nombres aleatorios tipo AA00 para cada ZIP ─────────────────────────────
  function nextCode() {
    if (usedCodes.size >= 67600) usedCodes.clear();
    let code;
    do {
      const random = new Uint32Array(1);
      crypto.getRandomValues(random);
      if (random[0] >= 4294966000) continue;
      const value = random[0] % 67600;
      code =
        String.fromCharCode(65 + Math.floor(value / 2600), 65 + (Math.floor(value / 100) % 26)) +
        String(value % 100).padStart(2, '0');
    } while (!code || usedCodes.has(code) || code === lastCode);
    usedCodes.add(code);
    lastCode = code;
    try {
      localStorage.setItem(LAST_CODE_KEY, code);
    } catch {
      /* almacenamiento no disponible */
    }
    return code;
  }

  function packageDownload(bytes, version) {
    const prefix = EXPORT_NAMING.prefixes[version];
    if (!prefix) throw new Error('Versión no válida.');
    return { bytes, name: prefix + ' ' + nextCode() + '.zip' };
  }

  /** Empaqueta los 4 ZIP (cada uno con su nombre) en un ZIP exterior sin compresion. */
  function buildAllVersionsBundle(filesByZipName) {
    const entries = {};
    for (const [zipName, bytes] of Object.entries(filesByZipName)) {
      const version = ZIP_TO_VERSION[zipName] || zipName.replace(/\.zip$/, '');
      const packaged = packageDownload(bytes, version);
      entries[packaged.name] = packaged.bytes;
    }
    return { bytes: window.fflate.zipSync(entries, { level: 0 }), name: EXPORT_NAMING.bundleFile };
  }

  return {
    ensurePayload: (onProgress, signal) => {
      throwIfAborted(signal);
      return ensurePayload(onProgress, signal);
    },
    exportSelection,
    exportAll,
    packageDownload,
    buildAllVersionsBundle,
    cancel,
  };
}
