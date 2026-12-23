// Estado del guardarropa: selects, reglas entre prendas, persistencia local,
// resumen de la seleccion y puente con el visor 3D (window.alokWardrobe).

import { FIELDS, VERSION_KEYS, VERSIONS, CATEGORY_LABELS } from './config.js';
import { ITEM_NAMES_ES } from './item-names.es.js';

const $ = (id) => document.getElementById(id);

const VERSION_STORAGE_KEY = 'alok-current-version';
const SELECTION_STORAGE_PREFIX = 'wardrobe-selection-';

// Reglas de compatibilidad entre prendas (los ids vienen del catalogo de datos).
const FULL_SET_HAIR_IDS = new Set(['hair-alien-x', 'hair-nguoi-nhen-full-set', 'hair-caption-american']);
const HEAD_ONLY_HAIR_IDS = new Set([
  'hair-chien-binh-tho',
  'hair-tho-black',
  'hair-tho-pink',
  'hair-tho-purple',
  'hair-tho-quay',
  'hair-tho-red',
  'hair-tho-thien-ha',
  'hair-tho-white',
  'hair-tho-yellow',
  'hair-quai-nhan-hu-khong',
]);
const NO_SHOES_BOTTOM_IDS = new Set([
  'bottom-quai-nhan-hu-khong-black',
  'bottom-quai-nhan-hu-khong-blue',
  'bottom-quai-nhan-hu-khong-white',
]);
const TITAN_TOP_IDS = new Set(['top-titan-tien-cong', 'top-titan-thiet-giap']);
const TITAN_MASK_IDS = new Set(['mask-titan-tien-cong', 'mask-titan-thiet-giap']);

/**
 * @param {object} options
 * @param {object} options.assets       datos del personaje ya cargados
 * @param {() => void} options.onExport     boton "Crear archivo mod"
 * @param {() => void} options.onExportAll  boton "Crear 4 versiones"
 */
export function initWardrobe({ assets, onExport, onExportAll }) {
  let currentAssets = assets;
  let exporting = false;

  const getVersion = () => window.currentAlokVersion || VERSION_KEYS[0];
  const getVoice = () => 'fish';
  const selection = () => Object.fromEntries(FIELDS.map((field) => [field, Number($(field).value)]));
  const picked = (field, sel = selection()) => currentAssets.itemCatalog[field][sel[field]];
  const storageKey = () => SELECTION_STORAGE_PREFIX + currentAssets.characterId + '-' + getVersion();

  // Capa solo visual: los nombres en espanol salen de item-names.es.js segun el id.
  // El catalogo, los ids, las reglas y la exportacion siguen usando los datos originales.
  function displayName(field, item) {
    if (Object.hasOwn(ITEM_NAMES_ES, item.id)) return ITEM_NAMES_ES[item.id];
    if (item.default) return 'Predeterminado';
    if (item.id === field + '-xoa') return 'Ninguno';
    return item.name;
  }

  function selectItemById(field, itemId) {
    const select = $(field);
    const index = currentAssets.itemCatalog[field].findIndex((item) => item.id === itemId);
    if (index >= 0 && [...select.options].some((option) => option.value === String(index))) {
      select.value = String(index);
    }
  }

  // ── Archivo que corresponde a la seleccion ────────────────────────────────
  function fileForSelection(sel = selection()) {
    const allDefault = FIELDS.every((field) => picked(field, sel).default);
    if ((!currentAssets.voiceProfile?.enabled || getVoice() === 'alok') && allDefault) {
      return currentAssets.originals[getVersion()] || null;
    }
    return { dynamic: true, url: 'alok-phoi-cheo-' + getVersion() + '.zip' };
  }

  function setDefaults() {
    for (const field of FIELDS) {
      const select = $(field);
      const index = currentAssets.itemCatalog[field].findIndex((item) => item.default);
      select.value = String(index);
    }
  }

  // ── Reglas entre prendas ───────────────────────────────────────────────────
  function applyFullSetHair() {
    const hairId = picked('hair').id;
    const clearFields = FULL_SET_HAIR_IDS.has(hairId)
      ? ['top', 'bottom', 'shoes', 'mask', 'face']
      : HEAD_ONLY_HAIR_IDS.has(hairId)
        ? ['mask', 'face']
        : [];
    for (const field of clearFields) selectItemById(field, field + '-xoa');
  }

  function applyBottomShoes() {
    if (NO_SHOES_BOTTOM_IDS.has(picked('bottom').id)) selectItemById('shoes', 'shoes-xoa');
  }

  function applyTitanRules(source) {
    const clearFields =
      source === 'top' && TITAN_TOP_IDS.has(picked('top').id)
        ? ['bottom', 'shoes']
        : source === 'mask' && TITAN_MASK_IDS.has(picked('mask').id)
          ? ['face']
          : [];
    for (const field of clearFields) selectItemById(field, field + '-xoa');
  }

  function applyMordecai(source) {
    if (source && (!['hair', 'mask'].includes(source) || picked(source).id !== source + '-mordecai')) return;
    if (!source && picked('hair').id !== 'hair-mordecai' && picked('mask').id !== 'mask-mordecai') return;
    for (const field of ['hair', 'top', 'bottom', 'shoes', 'mask', 'face']) {
      const isMordecaiPart = field === 'hair' || field === 'mask';
      selectItemById(field, field + '-' + (isMordecaiPart ? 'mordecai' : 'xoa'));
    }
  }

  function applyAllRules() {
    applyFullSetHair();
    applyTitanRules('top');
    applyBottomShoes();
    applyTitanRules('mask');
    applyMordecai();
  }

  // ── Poblado de selects ─────────────────────────────────────────────────────
  function populate() {
    const inventory = currentAssets.versionInventory[getVersion()];
    for (const field of FIELDS) {
      const select = $(field);
      select.replaceChildren();
      currentAssets.itemCatalog[field]
        .map((item, index) => ({ item, index }))
        .sort((a, b) => displayName(field, a.item).localeCompare(displayName(field, b.item), 'es', { sensitivity: 'base', numeric: true }))
        .forEach(({ item, index }) => {
          if (!inventory[field].includes(item.id)) return;
          const option = new Option(displayName(field, item), String(index));
          option.dataset.itemId = item.id;
          select.add(option);
        });
    }
    setDefaults();

    let saved;
    try {
      saved = JSON.parse(localStorage.getItem(storageKey()));
    } catch {
      saved = null;
    }
    if (saved && typeof saved === 'object') {
      for (const field of FIELDS) {
        const index = currentAssets.itemCatalog[field].findIndex((item) => item.id === saved[field]);
        const select = $(field);
        if ([...select.options].some((option) => option.value === String(index))) {
          select.value = String(index);
        }
      }
    }
    applyAllRules();
  }

  // ── Resumen y estado de botones ────────────────────────────────────────────
  function update() {
    const sel = selection();
    const file = fileForSelection(sel);
    const actionCaption = currentAssets.characterId === 'ignis' ? 'Puñetazo' : 'Acción';
    const captions = { ...CATEGORY_LABELS, action: actionCaption };

    const summaryEl = $('selection-summary');
    if (summaryEl) summaryEl.textContent = FIELDS.map(
      (field) => captions[field] + ': ' + displayName(field, picked(field, sel)),
    ).join(' · ');

    try {
      localStorage.setItem(storageKey(), JSON.stringify(Object.fromEntries(FIELDS.map((field) => [field, picked(field, sel).id]))));
    } catch {
      /* almacenamiento no disponible */
    }

    const appMode = !!window.__WARDROBE_APP_MODE__;
    const applied = !!window.__WARDROBE_APPLIED__;
    $('download').disabled = exporting || !file;
    $('download-all').disabled = exporting || !file;
    if (appMode) {
      $('download-all').style.display = 'none';
      $('download-label').textContent = exporting ? 'Aplicando…' : applied ? 'Restaurar' : 'Aplicar';
    } else {
      $('download-all').style.display = '';
      $('download-all-label').textContent = exporting ? 'Preparando archivo…' : 'Crear 4 versiones';
      $('download-label').textContent = exporting
        ? 'Preparando archivo…'
        : file
          ? file.dynamic
            ? 'Crear archivo mod · ' + (currentAssets.mixEngine.bases[getVersion()].physicalSize / 1048576).toFixed(2) + ' MB'
            : 'Descargar ' + currentAssets.characterName + ' original · ' + (file.bytes / 1048576).toFixed(2) + ' MB'
          : 'Esta combinación no tiene datos de exportación';
    }

    const status = $('status');
    status.classList.remove('error');
    if (appMode) {
      status.textContent = file
        ? applied
          ? 'Mod aplicado. Puedes restaurar para volver al estado anterior.'
          : ''
        : 'Esta combinación no tiene datos para aplicar.';
    } else {
      status.textContent = file
        ? FIELDS.every((field) => picked(field, sel).default)
          ? 'Archivo original de la versión seleccionada.'
          : ''
        : currentAssets.mixExportDeferred.includes(getVersion())
          ? 'La exportación de combinaciones para esta versión se añadirá cuando haya más datos.'
          : 'Esta combinación no tiene datos de exportación.';
    }

    window.dispatchEvent(new CustomEvent('wardrobe-change', { detail: sel }));
  }

  function updateCharacterLabels() {
    document.querySelector('.character-name').textContent = currentAssets.characterName.toUpperCase();
    const stage = document.querySelector('.stage');
    if (stage) stage.setAttribute('aria-label', 'Vista previa del personaje ' + currentAssets.characterName);
    const fallback = $('fallback');
    if (fallback) fallback.alt = currentAssets.characterName + ' con el conjunto seleccionado';
    const actionLabel = document.querySelector('label[for="action"] .row-label');
    if (actionLabel) actionLabel.textContent = currentAssets.characterId === 'ignis' ? 'Puñetazo' : 'Acción';
  }

  function updateVersionLabels() {
    const platform = $('platform-label');
    if (platform) platform.textContent = VERSIONS[getVersion()]?.label || '';
  }

  // ── API publica (la consume el visor 3D) ───────────────────────────────────
  const api = {
    get assets() {
      return currentAssets;
    },
    selection,
    getVersion,
    getVoice,
    picked,
    fileForSelection,
    ready: Promise.resolve(currentAssets.manifest),
  };
  window.alokWardrobe = api;

  // ── Eventos ────────────────────────────────────────────────────────────────
  const characterAssets = { alok: currentAssets };

  $('character').addEventListener('change', () => {
    if (exporting) {
      $('character').value = currentAssets.characterId;
      return;
    }
    const next = characterAssets[$('character').value];
    if (!next) return;
    currentAssets = next;
    currentAssets.manifest.combinations = currentAssets.versionCombinations[getVersion()] || {};
    populate();
    updateCharacterLabels();
    update();
  });

  for (const field of FIELDS) {
    $(field).addEventListener('change', () => {
      if (field === 'hair') applyFullSetHair();
      if (field === 'bottom') applyBottomShoes();
      if (field === 'top' || field === 'mask') applyTitanRules(field);
      if (field === 'hair' || field === 'mask') applyMordecai(field);
      update();
    });
  }

  $('wardrobe-form').addEventListener('submit', (event) => event.preventDefault());

  $('reset').addEventListener('click', () => {
    setDefaults();
    update();
  });

  $('randomize').addEventListener('click', () => {
    const before = JSON.stringify(selection());
    for (let trial = 0; trial < 12; trial++) {
      for (const field of FIELDS) {
        const select = $(field);
        const options = [...select.options].filter(
          (option) => currentAssets.itemCatalog[field][Number(option.value)].id !== field + '-xoa',
        );
        if (options.length) select.value = options[Math.floor(Math.random() * options.length)].value;
      }
      if (JSON.stringify(selection()) !== before) break;
    }
    applyAllRules();
    update();
  });

  $('version').addEventListener('change', () => {
    if (exporting) return;
    const chosen = Object.fromEntries(FIELDS.map((field) => [field, picked(field).id]));
    window.currentAlokVersion = $('version').value;
    try {
      localStorage.setItem(VERSION_STORAGE_KEY, getVersion());
    } catch {
      /* almacenamiento no disponible */
    }
    currentAssets.manifest.combinations = currentAssets.versionCombinations[getVersion()] || {};
    populate();
    for (const field of FIELDS) {
      const index = currentAssets.itemCatalog[field].findIndex((item) => item.id === chosen[field]);
      const select = $(field);
      if ([...select.options].some((option) => option.value === String(index))) {
        select.value = String(index);
      }
    }
    updateVersionLabels();
    update();
  });

  window.addEventListener('alok-version-change', () => {
    populate();
    updateVersionLabels();
    update();
  });

  window.addEventListener('wardrobe-apply-state', (event) => {
    if (event.detail?.source === 'native') update();
  });

  $('download').addEventListener('click', () => {
    if (!exporting) onExport?.();
  });
  $('download-all').addEventListener('click', () => {
    if (!exporting) onExportAll?.();
  });

  // ── Control de estado durante una exportacion ──────────────────────────────
  function setExporting(flag) {
    exporting = flag;
    document.querySelectorAll('select, #randomize, #reset').forEach((el) => {
      el.disabled = flag;
    });
    update();
  }

  function setStatus(text, isError = false) {
    const status = $('status');
    status.classList.toggle('error', isError);
    status.textContent = text;
  }

  updateCharacterLabels();
  updateVersionLabels();
  populate();
  update();

  return { api, setExporting, setStatus, isExporting: () => exporting };
}
