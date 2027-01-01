/**
 * Retrieve the runtime API base URL.
 * Order of precedence:
 * 1. window.titanhubDesktop.apiBase (Electron IPC / preload bridge — injected by
 *    the desktop main process, which is trusted local code)
 * 2. process.env.NEXT_PUBLIC_API_URL (build-time fallback)
 * 3. Fallback 'http://127.0.0.1:3001'
 *
 * Security note: the API base is deliberately NOT overridable at runtime by
 * page-controlled input. Previous versions honoured a `?apiBase=` URL
 * parameter (persisted into sessionStorage for the whole session) and a
 * `window.__TITANHUB_API_BASE__` global. A crafted link could therefore point
 * the app — and with it the user's login credentials, JWT and sync data — at
 * an attacker-controlled server. Those override paths were removed in v1.1.8;
 * the only runtime source left is the Electron preload bridge, which page
 * content cannot forge.
 */
export function getApiBase(): string {
  if (typeof window !== 'undefined') {
    // Check window.titanhubDesktop bridge (synchronous string injected by Electron preload)
    const desktop = (window as any).titanhubDesktop;
    if (desktop && typeof desktop.apiBase === 'string' && desktop.apiBase.length > 0) {
      return desktop.apiBase;
    }
  }

  return process.env.NEXT_PUBLIC_API_URL || 'http://127.0.0.1:3001';
}

/**
 * Dynamic API_BASE constant that resolves getApiBase() whenever evaluated or stringified.
 */
export const API_BASE = {
  toString: () => getApiBase(),
  valueOf: () => getApiBase(),
  [Symbol.toPrimitive]: () => getApiBase(),
} as unknown as string;

export function recordMediaView(params: {
  mediaType: string;
  mediaId: string;
  pluginId: string;
  title: string;
  cover?: string;
}) {
  fetch(`${API_BASE}/api/aggregate/view`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(params),
  }).catch(() => {
    // Trending count is best-effort; ignore failures.
  });
}
