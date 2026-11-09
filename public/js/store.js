/* Reactive State Store & Persistence Layer */
import { INITIAL_SEED, generateFeeHistory } from './mockData.js';
import { isSupabaseConnected } from './supabaseClient.js';

// Con el sistema real (Supabase) no se guarda nada de la demostración en el navegador
const LIVE = isSupabaseConnected();
const DEMO_KEYS = ['parke10_app_data', 'parke10_role', 'parke10_unit'];
const demoStorage = {
  get(key) { if (LIVE) return null; try { return localStorage.getItem(key); } catch { return null; } },
  set(key, value) { if (LIVE) return; try { localStorage.setItem(key, value); } catch { /* sin almacenamiento */ } }
};
if (LIVE) { try { DEMO_KEYS.forEach(k => localStorage.removeItem(k)); } catch { /* sin almacenamiento */ } }

// Pantalla en la que se estaba: sobrevive a recargar la página (solo en esta pestaña; se borra al cerrar sesión o la pestaña)
export const VIEW_KEY = 'sa_current_view';
const KNOWN_VIEWS = {
  propietario: ['propietario-dashboard', 'propietario-reservas', 'propietario-mis-reservas', 'propietario-cuotas', 'propietario-normas',
    'propietario-comunicados', 'propietario-perfil'],
  administradora: ['admin-dashboard', 'admin-cobranza', 'admin-morosidad', 'admin-reservas', 'admin-areas', 'admin-datos-pago',
    'admin-mantenimiento', 'admin-resultado', 'admin-caja', 'admin-normas', 'admin-home', 'admin-edificios', 'admin-usuarios',
    'admin-propietarios', 'admin-reportes', 'admin-comunicados', 'admin-configuracion', 'admin-auditoria']
};

class AppStore {
  constructor() {
    this.listeners = [];
    
    // Load state from LocalStorage or initialize with seed
    const savedData = demoStorage.get('parke10_app_data');
    if (savedData) {
      try {
        this.state = JSON.parse(savedData);
      } catch (e) {
        this.state = this.getInitialState();
      }
    } else {
      this.state = this.getInitialState();
      this.saveState();
    }

    this.migrateLegacyAreas();
    this.migrateRules();
    this.migrateFees();

    this.currentRole = demoStorage.get('parke10_role') || 'propietario'; // 'propietario' or 'administradora'
    this.currentUnitCode = demoStorage.get('parke10_unit') || '502';
    this.currentView = this.currentRole === 'propietario' ? 'propietario-dashboard' : 'admin-dashboard';
  }

  getInitialState() {
    return JSON.parse(JSON.stringify(INITIAL_SEED));
  }

  // Datos locales guardados antes de unificar la zona común en una sola terraza
  migrateLegacyAreas() {
    const areas = this.state.common_areas || [];
    if (areas.length === 1 && areas[0].id === 'area-terraza' && areas[0].schedule) return;
    const terraza = INITIAL_SEED.common_areas[0];
    this.state.common_areas = JSON.parse(JSON.stringify([terraza]));
    const remap = r => {
      if (r.area_id !== terraza.id) { r.area_id = terraza.id; r.area_name = terraza.name; }
    };
    (this.state.reservations || []).forEach(remap);
    (this.state.reservation_blocks || []).forEach(remap);
    this.saveState();
  }

  // Datos locales con una sola cuota por depto: agrega el campo period_month real
  // y completa los demás meses sin tocar los pagos ya registrados.
  migrateFees() {
    const fees = this.state.maintenance_fees || [];
    let changed = false;
    fees.forEach(f => {
      if (!f.period_month) { f.period_month = `${f.due_date.slice(0, 7)}-01`; changed = true; }
      if (!f.unit_id) { f.unit_id = `unit-${f.unit_code}`; changed = true; }
    });
    const have = new Set(fees.map(f => `${f.unit_code}|${f.period_month}`));
    generateFeeHistory().forEach(f => {
      if (!have.has(`${f.unit_code}|${f.period_month}`)) { fees.push(f); changed = true; }
    });
    this.state.maintenance_fees = fees;
    if (changed) this.saveState();
  }

  // Reemplaza las normas guardadas localmente por la versión oficial vigente
  migrateRules() {
    if (this.state.rules_version === INITIAL_SEED.rules_version) return;
    this.state.rules_version = INITIAL_SEED.rules_version;
    this.state.rules_intro = INITIAL_SEED.rules_intro;
    this.state.rules = JSON.parse(JSON.stringify(INITIAL_SEED.rules));
    this.saveState();
  }

  saveState() {
    demoStorage.set('parke10_app_data', JSON.stringify(this.state));
    this.notify();
  }

  resetToDefaults() {
    this.state = this.getInitialState();
    this.saveState();
  }

  // Role Management
  setRole(role) {
    this.currentRole = role;
    demoStorage.set('parke10_role', role);
    this.currentView = role === 'propietario' ? 'propietario-dashboard' : 'admin-dashboard';
    this.notify();
  }

  // Unit Selector Management
  setUnitCode(unitCode) {
    this.currentUnitCode = unitCode;
    demoStorage.set('parke10_unit', unitCode);
    this.notify();
  }

  // View Navigation
  setView(viewId) {
    this.currentView = viewId;
    try { sessionStorage.setItem(VIEW_KEY, viewId); } catch { /* sin acceso a sessionStorage */ }
    this.notify();
  }

  /** Tras recargar: vuelve a la pantalla en la que se estaba, si existe para este rol. Sin aviso a los suscriptores. */
  restoreSavedView() {
    try {
      const saved = sessionStorage.getItem(VIEW_KEY);
      if (saved && (KNOWN_VIEWS[this.currentRole] || []).includes(saved)) this.currentView = saved;
    } catch { /* sin acceso a sessionStorage */ }
  }

  // Pub/Sub Pattern
  subscribe(listener) {
    this.listeners.push(listener);
    return () => {
      this.listeners = this.listeners.filter(l => l !== listener);
    };
  }

  notify() {
    this.listeners.forEach(listener => listener(this.state, this.currentRole, this.currentView));
  }
}

export const store = new AppStore();
