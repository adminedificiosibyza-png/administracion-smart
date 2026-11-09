/* Dónde se guarda la sesión de inicio de sesión: en este dispositivo ("recordarme") o solo mientras el navegador siga abierto.
 * La persona lo elige con la casilla de la pantalla de ingreso. Lo que se guarda es la llave de la sesión, nunca la contraseña. */

const REMEMBER_KEY = 'sa_remember_session';   // '0' = solo esta sesión del navegador; cualquier otro valor = recordar

const safe = (fn, fallback = null) => { try { return fn(); } catch { return fallback; } };

/** ¿Se recuerda la sesión en este dispositivo? (por defecto sí) */
export function isSessionRemembered() {
  return safe(() => localStorage.getItem(REMEMBER_KEY) !== '0', true);
}

/** Guarda la elección: debe llamarse ANTES de iniciar sesión. */
export function setRememberSession(remember) {
  safe(() => localStorage.setItem(REMEMBER_KEY, remember ? '1' : '0'));
}

/**
 * Almacenamiento que usa el cliente de Supabase para la sesión.
 *  - Recordar: localStorage (queda al cerrar el navegador).
 *  - No recordar: sessionStorage (se borra al cerrar la pestaña o el navegador).
 * Lee de los dos sitios, así las sesiones ya iniciadas antes de este cambio siguen funcionando.
 */
export function createAuthStorage() {
  return {
    getItem: (key) => safe(() => {
      const kept = localStorage.getItem(key);
      return kept !== null ? kept : sessionStorage.getItem(key);
    }),
    setItem: (key, value) => safe(() => {
      const keep = isSessionRemembered();
      (keep ? localStorage : sessionStorage).setItem(key, value);
      (keep ? sessionStorage : localStorage).removeItem(key);   // nunca queda copia en el otro sitio
    }),
    removeItem: (key) => safe(() => {
      localStorage.removeItem(key);
      sessionStorage.removeItem(key);
    })
  };
}
