// Arranque del visor 3D.
//
// El runtime 3D (vendor/wardrobe-preview.js) es un bundle de Three.js + logica
// de render, animacion y VFX. Se carga como script clasico cuando el guardarropa
// ya expuso window.alokWardrobe; el runtime se encarga de crear el canvas,
// escuchar "wardrobe-change" y actualizar la vista.

import { VIEWER_RUNTIME } from './config.js';

/** Pide un contexto WebGL de mejor calidad antes de que el runtime lo cree. */
function installGraphicsContext() {
  const nativeGetContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function (type, attrs) {
    if (typeof type === 'string' && /^(webgl2?|experimental-webgl)$/.test(type)) {
      attrs = Object.assign({}, attrs || {}, {
        antialias: true,
        powerPreference: 'high-performance',
        preserveDrawingBuffer: true,
      });
    }
    return nativeGetContext.call(this, type, attrs);
  };
}

export function initViewer() {
  installGraphicsContext();

  // Doble clic en el visor = volver a la vista frontal (igual que "Restablecer").
  const viewport = document.getElementById('viewport');
  const front = document.getElementById('front');
  viewport?.addEventListener('dblclick', () => front?.click());

  return new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = VIEWER_RUNTIME;
    script.onload = () => resolve();
    script.onerror = () => reject(new Error('No se pudo cargar el visor 3D.'));
    document.body.append(script);
  });
}
