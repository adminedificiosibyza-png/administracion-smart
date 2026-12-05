/* Propietario Announcements View
 * Cada comunicado aparece cerrado (título, fecha y "Nuevo" si no lo abrió). Al abrirlo cuenta como leído,
 * y el contador del menú baja. Los no leídos van primero y resaltados. */
import { announcementService } from '../../services/announcementService.js';
import { authService } from '../../services/authService.js';
import { isSupabaseConnected } from '../../supabaseClient.js';
import { formatDate } from '../../config.js';
import { alertDialog } from '../../ui/dialog.js';

const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

// Avisa al menú (computador y celular) que cambió la cantidad de comunicados sin leer
const notifyReadChange = () => window.dispatchEvent(new CustomEvent('announcements:read'));

/**
 * @param readIds Set con los comunicados ya abiertos (null = modo demostración: no se registra lectura)
 */
function renderList(container, announcements, buildingName, { isLive, readIds, buildingId }) {
  const isRead = ann => !readIds || readIds.has(ann.id);
  // No leídos primero; dentro de cada grupo, del más reciente al más antiguo
  const sorted = [...announcements].sort((a, b) =>
    (isRead(a) - isRead(b)) || String(b.date).localeCompare(String(a.date)) || String(b.created_at).localeCompare(String(a.created_at)));
  const unread = sorted.filter(a => !isRead(a)).length;

  container.innerHTML = `
    <div class="card" style="margin-bottom: 1.5rem;">
      <div class="card-header">
        <h2 class="card-title"><i data-lucide="megaphone"></i> Comunicados de la Administración</h2>
        <span class="badge badge-building">${esc(buildingName || 'PARKE10')}</span>
      </div>
      <p>Avisos, boletines informativos y citaciones oficiales para los residentes. Toque un comunicado para leerlo.</p>
      ${unread > 0 ? `
      <div class="ann-summary">
        <span><strong>${unread}</strong> ${unread === 1 ? 'comunicado sin leer' : 'comunicados sin leer'}</span>
        <button class="btn btn-outline btn-sm" id="ann-read-all"><i data-lucide="check-check"></i> Marcar todos como leídos</button>
      </div>` : ''}
    </div>

    <div class="ann-list">
      ${sorted.length === 0 ? `
        <div class="card" style="text-align: center; padding: 2rem;">
          <p style="color: var(--text-dim);">No hay comunicados publicados recientemente.</p>
        </div>
      ` : sorted.map(ann => `
        <div class="ann-card ${isRead(ann) ? '' : 'unread'}" data-ann="${esc(ann.id)}">
          <button type="button" class="ann-head" aria-expanded="false">
            <span class="ann-dot" aria-hidden="true"></span>
            <span class="ann-head-main">
              <span class="ann-meta">
                ${isRead(ann) ? '' : '<span class="badge ann-new">Nuevo</span>'}
                <span class="badge badge-building">${esc(ann.category)}</span>
                <span class="ann-date"><i data-lucide="calendar"></i> ${formatDate(ann.date)}</span>
              </span>
              <span class="ann-title">${esc(ann.title)}</span>
            </span>
            <i data-lucide="chevron-down" class="ann-chevron"></i>
          </button>
          <div class="ann-body" hidden>
            <p>${esc(ann.content)}</p>
            ${ann.attachment_url && isLive ? `
              <div class="ann-attach">
                <button class="btn btn-outline btn-sm" data-attach="${esc(ann.id)}">
                  <i data-lucide="paperclip"></i> Ver adjunto (${esc(announcementService.attachmentName(ann.attachment_url))})
                </button>
              </div>` : ''}
          </div>
        </div>
      `).join('')}
    </div>
  `;

  // Abrir / cerrar; al abrir uno no leído se registra la lectura
  container.querySelectorAll('.ann-card').forEach(card => {
    const head = card.querySelector('.ann-head');
    head.addEventListener('click', async () => {
      const open = card.classList.toggle('open');
      card.querySelector('.ann-body').hidden = !open;
      head.setAttribute('aria-expanded', String(open));
      if (!open || !readIds || !card.classList.contains('unread')) return;
      card.classList.remove('unread');
      card.querySelector('.ann-new')?.remove();
      readIds.add(card.dataset.ann);
      const left = sorted.filter(a => !isRead(a)).length;
      const summary = container.querySelector('.ann-summary');
      if (summary) {
        if (left === 0) summary.remove();
        else summary.querySelector('strong').textContent = left;
      }
      try {
        await announcementService.markRead(card.dataset.ann);
        notifyReadChange();
      } catch { /* si falla, se volverá a mostrar como nuevo la próxima vez */ }
    });
  });

  container.querySelector('#ann-read-all')?.addEventListener('click', async (e) => {
    e.currentTarget.disabled = true;
    try {
      await announcementService.markAllRead(buildingId);
      sorted.forEach(a => readIds.add(a.id));
      notifyReadChange();
      renderList(container, announcements, buildingName, { isLive, readIds, buildingId });
    } catch (err) {
      e.currentTarget.disabled = false;
      alertDialog({ tone: 'danger', message: err.message });
    }
  });

  container.querySelectorAll('[data-attach]').forEach(btn => btn.addEventListener('click', async () => {
    const ann = announcements.find(a => a.id === btn.dataset.attach);
    if (!ann) return;
    // La pestaña se abre antes de la consulta para que el navegador no la bloquee
    const win = window.open('', '_blank');
    try {
      const url = await announcementService.getAttachmentUrl(ann.attachment_url);
      if (win) win.location.href = url; else window.location.href = url;
    } catch (err) {
      if (win) win.close();
      alertDialog({ tone: 'danger', message: err.message });
    }
  }));

  if (window.lucide) window.lucide.createIcons();
}

export function renderPropietarioComunicados() {
  const container = document.createElement('div');
  container.className = 'fade-in';

  if (isSupabaseConnected() && authService.getContext()) {
    const active = authService.getActiveAssignment();
    if (!active) {
      container.innerHTML = '<div class="card"><p>Todavía no tiene un departamento asignado.</p></div>';
      return container;
    }
    container.innerHTML = '<div class="card" style="text-align:center; color: var(--text-dim);">Cargando comunicados...</div>';
    (async () => {
      try {
        const list = (await announcementService.loadForBuilding(active.building_id)).filter(a => a.is_published);
        let readIds;
        try { readIds = await announcementService.loadMyReads(list.map(a => a.id)); }
        catch { readIds = new Set(list.map(a => a.id)); }   // si no se puede saber, no se marca nada como nuevo
        renderList(container, list, active.building_name, { isLive: true, readIds, buildingId: active.building_id });
      } catch (err) {
        container.innerHTML = `<div class="card"><p style="color: var(--status-danger);">${esc(err.message)}</p></div>`;
      }
    })();
    return container;
  }

  renderList(container, announcementService.getPublishedAnnouncements(), '', { isLive: false, readIds: null, buildingId: null });
  return container;
}
