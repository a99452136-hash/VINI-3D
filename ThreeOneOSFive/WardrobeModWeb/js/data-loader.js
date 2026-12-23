// Carga de payloads .gz/.bin: descarga con progreso, descompone gzip y
// reconstruye las referencias compartidas del JSON ("pool").

const SHARED_MARKER = '__alok_shared_value__';

function throwIfAborted(signal) {
  if (signal?.aborted) throw new DOMException('Creación de archivo cancelada', 'AbortError');
}

async function gunzipToText(blob) {
  if (typeof DecompressionStream !== 'undefined') {
    const stream = blob.stream().pipeThrough(new DecompressionStream('gzip'));
    return new Response(stream).text();
  }
  const bytes = new Uint8Array(await blob.arrayBuffer());
  return new TextDecoder().decode(window.fflate.gunzipSync(bytes));
}

/** Sustituye cada { __alok_shared_value__: n } por pool[n]. */
function restoreSharedValues(parsed) {
  const pool = parsed.pool;
  const restore = (value) => {
    if (!value || typeof value !== 'object') return value;
    if (SHARED_MARKER in value) return pool[value[SHARED_MARKER]];
    if (Array.isArray(value)) return value.map(restore);
    const out = {};
    for (const [key, child] of Object.entries(value)) out[key] = restore(child);
    return out;
  };
  return restore(parsed.root);
}

/**
 * Descarga uno o varios trozos, los une, descomprime el gzip y devuelve el
 * objeto `root` con las referencias compartidas ya resueltas.
 *
 * @param {string|string[]} url
 * @param {number} totalBytes  total de bytes descargados (comprimidos), solo para el %
 * @param {{ onProgress?: (percent: number) => void, signal?: AbortSignal }} options
 */
export async function loadPayload(url, totalBytes, { onProgress, signal } = {}) {
  const urls = Array.isArray(url) ? url : [url];
  let loaded = 0;
  let lastPercent = -1;

  const chunks = await Promise.all(
    urls.map(async (partUrl) => {
      throwIfAborted(signal);
      const response = await fetch(partUrl, { signal });
      if (!response.ok) {
        throw new Error(`No se pudieron cargar los datos (${response.status}): ${partUrl}`);
      }
      const partChunks = [];
      const reader = response.body.getReader();
      for (;;) {
        throwIfAborted(signal);
        const { done, value } = await reader.read();
        if (done) break;
        partChunks.push(value);
        loaded += value.byteLength;
        const percent = Math.min(100, Math.floor((loaded / totalBytes) * 100));
        if (percent !== lastPercent) {
          lastPercent = percent;
          onProgress?.(percent);
        }
      }
      return partChunks;
    }),
  );

  throwIfAborted(signal);
  const text = await gunzipToText(new Blob(chunks.flat()));
  throwIfAborted(signal);
  return restoreSharedValues(JSON.parse(text));
}
