// Selector visual de prendas: sustituye cada <select> por un boton que abre un
// <dialog> con buscador, miniatura y lista de opciones.

import { FIELDS } from './config.js';
import { ITEM_ICON_IDS } from './icon-manifest.js';

const normalize = (text) =>
  text
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase();

const iconUrlFor = (field, option) => {
  const id = option?.dataset.itemId;
  return ITEM_ICON_IDS.has(id)
    ? './assets/item-icons/' + id + '.webp'
    : './assets/category-icons/' + field + '.webp';
};

export function initItemPicker() {
  const pickers = new Map();
  let active = null;

  const dialog = document.createElement('dialog');
  dialog.className = 'item-picker-dialog';
  dialog.innerHTML = `
    <div class="item-picker-head">
      <strong id="item-picker-title">Elegir prenda</strong>
      <button type="button" class="item-picker-close" aria-label="Cerrar">✕</button>
    </div>
    <input class="item-picker-search" type="search" placeholder="Buscar prenda…" aria-label="Buscar prenda">
    <div class="item-picker-list" role="listbox" aria-labelledby="item-picker-title"></div>`;
  document.body.append(dialog);

  const list = dialog.querySelector('.item-picker-list');
  const search = dialog.querySelector('.item-picker-search');
  const title = dialog.querySelector('#item-picker-title');
  const closeButton = dialog.querySelector('.item-picker-close');

  function makeImage(field, option) {
    const img = new Image();
    img.src = iconUrlFor(field, option);
    img.alt = '';
    img.width = 38;
    img.height = 38;
    img.loading = 'lazy';
    return img;
  }

  function sync() {
    for (const [field, { select, button }] of pickers) {
      const option = select.selectedOptions[0];
      button.replaceChildren(makeImage(field, option));
      const text = document.createElement('span');
      text.textContent = option?.textContent || 'Cargando…';
      button.append(text);
      button.disabled = select.disabled || !select.options.length;
    }
  }

  function render() {
    if (!active) return;
    const { field, select } = active;
    const term = normalize(search.value);
    list.replaceChildren();

    for (const option of select.options) {
      if (!normalize(option.textContent).includes(term)) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'item-picker-option';
      button.setAttribute('role', 'option');
      button.setAttribute('aria-selected', String(option.selected));
      button.append(makeImage(field, option), document.createTextNode(option.textContent));
      button.addEventListener('click', () => {
        select.value = option.value;
        select.dispatchEvent(new Event('change', { bubbles: true }));
        sync();
        dialog.close();
      });
      list.append(button);
    }

    if (!list.children.length) {
      const empty = document.createElement('p');
      empty.className = 'item-picker-empty';
      empty.textContent = 'No se encontraron prendas';
      list.append(empty);
    }
  }

  for (const field of FIELDS) {
    const select = document.getElementById(field);
    if (!select) continue;

    const label = document.querySelector('label[for="' + field + '"]');
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'item-picker-button';
    button.setAttribute('aria-haspopup', 'dialog');
    button.setAttribute('aria-label', 'Elegir ' + (label?.textContent || field));

    select.parentElement.classList.add('picker-ready');
    select.parentElement.append(button);
    pickers.set(field, { select, button });

    button.addEventListener('click', () => {
      active = { field, select, button };
      title.textContent = 'Elegir ' + (label?.textContent || field);
      search.value = '';
      render();

      // En pantallas tactiles se evita que el teclado virtual tape la lista.
      const coarse = window.matchMedia('(pointer:coarse)').matches;
      if (coarse) {
        search.readOnly = true;
        search.tabIndex = -1;
      }
      dialog.showModal();
      if (!coarse) {
        search.focus();
      } else {
        requestAnimationFrame(() => {
          document.activeElement?.blur();
          setTimeout(() => {
            search.readOnly = false;
            search.tabIndex = 0;
          }, 300);
        });
      }
    });

    new MutationObserver(() => {
      sync();
      if (dialog.open && active?.field === field) render();
    }).observe(select, { childList: true, attributes: true, subtree: true });

    select.addEventListener('change', sync);
  }

  search.addEventListener('input', render);
  closeButton.addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => active?.button.focus());

  // Cerrar al pulsar fuera de la tarjeta.
  dialog.addEventListener('click', (event) => {
    if (event.target !== dialog) return;
    const rect = dialog.getBoundingClientRect();
    const outside = event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom;
    if (outside) dialog.close();
  });

  // Navegacion con teclado dentro de la lista.
  list.addEventListener('keydown', (event) => {
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
    const buttons = [...list.querySelectorAll('button')];
    if (!buttons.length) return;
    event.preventDefault();
    const current = buttons.indexOf(document.activeElement);
    const target =
      event.key === 'Home'
        ? 0
        : event.key === 'End'
          ? buttons.length - 1
          : Math.max(0, Math.min(buttons.length - 1, current + (event.key === 'ArrowDown' ? 1 : -1)));
    buttons[target].focus();
  });

  window.addEventListener('wardrobe-change', sync);
  sync();
}
