/* Áreas comunes del edificio activo: crear, editar horarios, activar/desactivar y eliminar */
import { activeBuilding } from '../../services/activeBuilding.js';
import { reservationAdminApi } from '../../services/reservationLive.js';
import { isSupabaseConnected } from '../../supabaseClient.js';
import { openAppModal } from '../../ui/credentials.js';
import { confirmDialog, alertDialog } from '../../ui/dialog.js';

const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const hhmm = v => String(v || '').slice(0, 5);

// 08:00 -> 8:00 a.m.
function to12h(t) {
  const [h, m] = hhmm(t).split(':').map(Number);
  return `${h % 12 === 0 ? 12 : h % 12}:${String(m).padStart(2, '0')} ${h >= 12 ? 'p.m.' : 'a.m.'}`;
}

export function renderAdminAreas() {
  const container = document.createElement('div');
  container.className = 'fade-in';

  if (!isSupabaseConnected()) {
    container.innerHTML = '<div class="card" style="max-width:640px;"><p>La gestión de áreas comunes por edificio solo está disponible con Supabase conectado.</p></div>';
    return container;
  }
  const building = activeBuilding.get();
  if (!building) return container;

  let areas = [];

  function render() {
    container.innerHTML = `
      <div class="card" style="margin-bottom: 1.5rem;">
        <div class="card-header">
          <h2 class="card-title"><i data-lucide="umbrella"></i> Áreas Comunes — ${esc(building.name)}</h2>
          <button class="btn btn-primary btn-sm" id="area-new"><i data-lucide="plus"></i> Nueva área</button>
        </div>
        <p>Áreas que los propietarios de <strong>${esc(building.name)}</strong> pueden reservar, cada una con su horario de uso.
          Un edificio sin piscina, por ejemplo, simplemente no tiene esa área.</p>
      </div>
      <div class="building-list">
        ${areas.length ? areas.map(a => `
          <div class="building-row ${a.is_active ? '' : 'inactive'}">
            <div class="building-avatar-lg" style="background: var(--primary); overflow: hidden;">${a.image_url
              ? `<img src="${esc(a.image_url)}" alt="${esc(a.name)}" style="width: 100%; height: 100%; object-fit: cover; object-position: ${Number(a.image_focus_x ?? 50)}% ${Number(a.image_focus_y ?? 40)}%;">`
              : '<i data-lucide="umbrella"></i>'}</div>
            <div class="building-main">
              <strong>${esc(a.name)}</strong>
              <div class="building-tags">${a.is_active ? '<span class="tag tag-primary">Activa</span>' : '<span class="tag tag-muted">Inactiva</span>'}</div>
              ${a.description ? `<span class="cell-note">${esc(a.description)}</span>` : ''}
            </div>
            <div class="building-metrics">
              <div><span>Lunes a viernes</span><strong>${to12h(a.weekday_open)} – ${to12h(a.weekday_close)}</strong></div>
              <div><span>Sábado y domingo</span><strong>${to12h(a.weekend_open)} – ${to12h(a.weekend_close)}</strong></div>
            </div>
            <div class="building-actions">
              <button class="btn-icon" data-act="edit" data-id="${a.id}" title="Editar"><i data-lucide="square-pen"></i></button>
              <button class="btn-icon ${a.is_active ? 'danger' : 'ok'}" data-act="toggle" data-id="${a.id}" title="${a.is_active ? 'Desactivar' : 'Activar'}"><i data-lucide="${a.is_active ? 'ban' : 'rotate-ccw'}"></i></button>
              <button class="btn-icon danger" data-act="delete" data-id="${a.id}" title="Eliminar"><i data-lucide="trash-2"></i></button>
            </div>
          </div>`).join('') : `<div class="card" style="text-align:center; color: var(--text-dim);">Este edificio todavía no tiene áreas comunes. Cree la primera con "Nueva área".</div>`}
      </div>`;

    container.querySelector('#area-new').addEventListener('click', () => openForm(null));
    container.querySelectorAll('[data-act]').forEach(btn => btn.addEventListener('click', () => {
      const area = areas.find(a => a.id === btn.dataset.id);
      if (!area) return;
      if (btn.dataset.act === 'edit') openForm(area);
      if (btn.dataset.act === 'toggle') toggle(area);
      if (btn.dataset.act === 'delete') remove(area);
    }));
    if (window.lucide) window.lucide.createIcons();
  }

  async function reload() {
    try {
      areas = await reservationAdminApi.listAreas(building.id);
      render();
    } catch (err) {
      container.innerHTML = `
        <div class="card" style="text-align:center;">
          <p style="color: var(--status-danger); margin-bottom: 1rem;">${esc(err.message)}</p>
          <button class="btn btn-primary btn-sm" id="areas-retry">Reintentar</button>
        </div>`;
      container.querySelector('#areas-retry').addEventListener('click', () => { start(); });
    }
  }

  async function start() {
    container.innerHTML = '<div class="card" style="text-align:center; color: var(--text-dim);">Cargando áreas...</div>';
    await reload();
  }

  const payloadOf = (a, overrides = {}) => ({
    id: a.id, building_id: building.id, name: a.name, description: a.description || '',
    weekday_open: hhmm(a.weekday_open), weekday_close: hhmm(a.weekday_close),
    weekend_open: hhmm(a.weekend_open), weekend_close: hhmm(a.weekend_close),
    is_active: a.is_active, ...overrides
  });

  async function toggle(area) {
    try {
      if (area.is_active) {
        const ok = await confirmDialog({
          title: `Desactivar ${area.name}`,
          message: 'Los propietarios dejarán de poder solicitar reservas de esta área. Las reservas ya aprobadas se conservan. Puede reactivarla cuando quiera.',
          confirmText: 'Desactivar', danger: true
        });
        if (!ok) return;
      }
      await reservationAdminApi.saveArea(payloadOf(area, { is_active: !area.is_active }));
      reload();
    } catch (err) { alertDialog({ tone: 'danger', message: err.message }); }
  }

  async function remove(area) {
    const ok = await confirmDialog({
      title: `Eliminar ${area.name}`,
      message: 'Solo se puede eliminar un área que nunca tuvo reservas ni bloqueos. Si ya los tuvo, desactívela en su lugar.',
      confirmText: 'Eliminar', danger: true
    });
    if (!ok) return;
    try {
      await reservationAdminApi.deleteArea(area.id, area.image_path);
      reload();
    } catch (err) { alertDialog({ tone: 'danger', message: err.message }); }
  }

  function openForm(area) {
    const editing = !!area;
    const v = area || { name: '', description: '', weekday_open: '08:00', weekday_close: '18:00', weekend_open: '08:00', weekend_close: '20:00', is_active: true };
    const modal = openAppModal(`<i data-lucide="umbrella" style="color: var(--primary);"></i> ${editing ? 'Editar área común' : 'Nueva área común'}`, `
      <form id="area-form" novalidate>
        <div class="form-group"><label class="form-label" for="af-name">Nombre *</label>
          <input type="text" id="af-name" class="form-control" maxlength="100" value="${esc(v.name)}" placeholder="Ej: Terraza, Sala de reuniones" required></div>
        <div class="form-group"><label class="form-label" for="af-desc">Descripción (opcional)</label>
          <input type="text" id="af-desc" class="form-control" value="${esc(v.description)}"></div>
        <div class="form-group"><label class="form-label" for="af-photo">Foto del área (opcional)</label>
          <div id="af-preview" style="margin-bottom: 0.5rem;" ${v.image_url ? '' : 'hidden'}>
            <p class="cell-note" style="margin: 0 0 0.35rem;"><strong>Arrastre la foto</strong> (con el mouse o el dedo) para elegir qué parte se ve.</p>
            <div class="photo-frame-label">Así se verá en computador</div>
            <div class="photo-frame photo-frame-wide"><img data-frame-img ${v.image_url ? `src="${esc(v.image_url)}"` : ''} alt="Vista previa en computador"></div>
            <div class="photo-frame-label">Así se verá en celular</div>
            <div class="photo-frame photo-frame-phone"><img data-frame-img ${v.image_url ? `src="${esc(v.image_url)}"` : ''} alt="Vista previa en celular"></div>
            <button type="button" class="btn btn-outline btn-sm" id="af-photo-remove" style="margin-top: 0.6rem;"><i data-lucide="trash-2"></i> Quitar foto</button>
          </div>
          <input type="file" id="af-photo" class="form-control" accept="image/jpeg,image/png,image/webp">
          <span class="cell-note">Mejor panorámica (horizontal), con lo importante al centro: se muestra como portada a todo el ancho. Se reduce automáticamente antes de subirla.</span></div>
        <h4 class="form-section">Horario de uso</h4>
        <div class="form-grid">
          <div class="form-group"><label class="form-label" for="af-wd-open">Lunes a viernes: desde</label><input type="time" step="1800" id="af-wd-open" class="form-control" value="${hhmm(v.weekday_open)}" required></div>
          <div class="form-group"><label class="form-label" for="af-wd-close">Lunes a viernes: hasta</label><input type="time" step="1800" id="af-wd-close" class="form-control" value="${hhmm(v.weekday_close)}" required></div>
          <div class="form-group"><label class="form-label" for="af-we-open">Sábado y domingo: desde</label><input type="time" step="1800" id="af-we-open" class="form-control" value="${hhmm(v.weekend_open)}" required></div>
          <div class="form-group"><label class="form-label" for="af-we-close">Sábado y domingo: hasta</label><input type="time" step="1800" id="af-we-close" class="form-control" value="${hhmm(v.weekend_close)}" required></div>
        </div>
        <label class="checkbox-group"><input type="checkbox" id="af-active" ${v.is_active ? 'checked' : ''}><span class="checkbox-label">Disponible para reservas</span></label>
        <div id="af-error" class="form-error" hidden></div>
        <div style="display:flex; gap:1rem; justify-content:flex-end; margin-top:1.25rem;">
          <button type="button" class="btn btn-secondary" id="af-cancel">Cancelar</button>
          <button type="submit" class="btn btn-primary" id="af-submit">${editing ? 'Guardar cambios' : 'Crear área'}</button>
        </div>
      </form>`);

    // Foto: se elige aquí y se sube al guardar
    let photoFile = null, removePhoto = false, previewUrl = null;
    // Encuadre: punto de enfoque en % (50/50 = centro). Se arrastra la foto dentro de los marcos de vista previa.
    const focus = { x: Number(v.image_focus_x ?? 50), y: Number(v.image_focus_y ?? 40) };
    let focusChanged = false;
    const frameImgs = [...document.getElementById('modal-body').querySelectorAll('[data-frame-img]')];
    const applyFocus = () => frameImgs.forEach(img => { img.style.objectPosition = `${focus.x}% ${focus.y}%`; });
    applyFocus();
    document.getElementById('modal-body').querySelectorAll('.photo-frame').forEach(frame => {
      const img = frame.querySelector('img');
      frame.addEventListener('pointerdown', (e) => {
        if (!img.naturalWidth) return;
        frame.setPointerCapture(e.pointerId);
        const start = { px: e.clientX, py: e.clientY, x: focus.x, y: focus.y };
        const box = frame.getBoundingClientRect();
        const scale = Math.max(box.width / img.naturalWidth, box.height / img.naturalHeight);   // la foto cubre el marco
        const overflowX = img.naturalWidth * scale - box.width, overflowY = img.naturalHeight * scale - box.height;
        const clamp = n => Math.max(0, Math.min(100, n));
        const move = (ev) => {
          // Arrastrar a la derecha muestra la parte izquierda: el enfoque baja (y al revés)
          if (overflowX > 1) focus.x = clamp(start.x - ((ev.clientX - start.px) / overflowX) * 100);
          if (overflowY > 1) focus.y = clamp(start.y - ((ev.clientY - start.py) / overflowY) * 100);
          focusChanged = true;
          applyFocus();
        };
        const stop = () => { frame.removeEventListener('pointermove', move); frame.removeEventListener('pointerup', stop); frame.removeEventListener('pointercancel', stop); };
        frame.addEventListener('pointermove', move);
        frame.addEventListener('pointerup', stop);
        frame.addEventListener('pointercancel', stop);
      });
    });
    const showPreview = (src) => {
      modal.$('af-preview').hidden = !src;
      if (src) frameImgs.forEach(img => { img.src = src; });
    };
    modal.$('af-photo').onchange = (e) => {
      if (previewUrl) URL.revokeObjectURL(previewUrl);
      photoFile = e.target.files[0] || null;
      previewUrl = photoFile ? URL.createObjectURL(photoFile) : null;
      if (photoFile) { removePhoto = false; focus.x = 50; focus.y = 40; focusChanged = true; applyFocus(); }   // foto nueva: empieza centrada
      showPreview(previewUrl || (removePhoto ? null : v.image_url));
    };
    modal.$('af-photo-remove').onclick = () => {
      photoFile = null; removePhoto = true;
      modal.$('af-photo').value = '';
      showPreview(null);
    };

    modal.$('af-cancel').onclick = modal.close;
    modal.$('area-form').onsubmit = async (e) => {
      e.preventDefault();
      const errBox = modal.$('af-error');
      errBox.hidden = true;
      const submit = modal.$('af-submit');
      submit.disabled = true;
      try {
        const saved = await reservationAdminApi.saveArea({
          id: editing ? area.id : null,
          building_id: building.id,
          name: modal.$('af-name').value,
          description: modal.$('af-desc').value,
          weekday_open: modal.$('af-wd-open').value, weekday_close: modal.$('af-wd-close').value,
          weekend_open: modal.$('af-we-open').value, weekend_close: modal.$('af-we-close').value,
          is_active: modal.$('af-active').checked
        });
        // El área ya quedó guardada: si la foto falla, se avisa sin perder lo demás
        let photoError = null;
        try {
          if (photoFile) await reservationAdminApi.setAreaPhoto({ buildingId: building.id, areaId: saved.id, file: photoFile });
          else if (removePhoto && editing && area.image_path) await reservationAdminApi.removeAreaPhoto(area.id);
          // Encuadre: si hay foto (nueva o la que ya tenía) y se movió, se guarda
          if (focusChanged && !removePhoto && (photoFile || (editing && area.image_path))) await reservationAdminApi.setAreaFocus(saved.id, focus.x, focus.y);
        } catch (err) { photoError = err.message; }
        modal.close();
        reload();
        if (photoError) alertDialog({ tone: 'warning', title: 'El área se guardó, pero la foto no', message: `${photoError} Puede intentarlo de nuevo desde "Editar".` });
      } catch (err) {
        errBox.textContent = err.message; errBox.hidden = false; submit.disabled = false;
      }
    };
  }

  start();
  return container;
}
