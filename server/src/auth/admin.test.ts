import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { Hono } from 'hono';
import { requireAuth, signUserToken } from './jwt';
import { requirePluginAdmin, isAdminUsername } from './admin';
import { initLocalSession, resetLocalSession } from './local-session';

// Controllable fake user row returned by the mocked drizzle select chain.
const dbState = vi.hoisted(() => ({
  user: null as { username: string; role: string } | null,
}));

vi.mock('../db/db', () => ({
  db: {
    select: () => ({
      from: () => ({
        where: () => ({
          limit: async () => (dbState.user ? [dbState.user] : []),
        }),
      }),
    }),
  },
}));

type Env = { Variables: { userId: string } };

function buildApp() {
  const app = new Hono<Env>();
  app.post('/api/plugins', requireAuth, requirePluginAdmin, (c) => c.json({ success: true }));
  app.delete('/api/plugins/:id', requireAuth, requirePluginAdmin, (c) => c.json({ success: true }));
  return app;
}

async function bearer(userId: string): Promise<string> {
  return `Bearer ${await signUserToken(userId)}`;
}

describe('requirePluginAdmin (cloud mode)', () => {
  beforeEach(() => {
    dbState.user = null;
    delete process.env.TITANHUB_ADMIN_USERNAMES;
    delete process.env.TITANHUB_ADMIN_EMAILS;
  });

  afterEach(() => {
    delete process.env.TITANHUB_ADMIN_USERNAMES;
    delete process.env.TITANHUB_ADMIN_EMAILS;
  });

  it('rejects unauthenticated writes with 401 (from requireAuth)', async () => {
    const res = await buildApp().request('/api/plugins', { method: 'POST' });
    expect(res.status).toBe(401);
  });

  it('forbids a regular registered user from installing a plugin (403)', async () => {
    dbState.user = { username: 'alice', role: 'user' };
    const res = await buildApp().request('/api/plugins', {
      method: 'POST',
      headers: { Authorization: await bearer('user-alice') },
    });
    expect(res.status).toBe(403);
  });

  it('forbids a regular user from deleting a plugin (403)', async () => {
    dbState.user = { username: 'alice', role: 'user' };
    const res = await buildApp().request('/api/plugins/demo', {
      method: 'DELETE',
      headers: { Authorization: await bearer('user-alice') },
    });
    expect(res.status).toBe(403);
  });

  it('allows a user whose stored role is admin', async () => {
    dbState.user = { username: 'root', role: 'admin' };
    const res = await buildApp().request('/api/plugins', {
      method: 'POST',
      headers: { Authorization: await bearer('user-root') },
    });
    expect(res.status).toBe(200);
  });

  it('allows a user on the TITANHUB_ADMIN_USERNAMES allowlist even with role=user', async () => {
    process.env.TITANHUB_ADMIN_USERNAMES = 'Boss, second-admin';
    dbState.user = { username: 'boss', role: 'user' };
    const res = await buildApp().request('/api/plugins', {
      method: 'POST',
      headers: { Authorization: await bearer('user-boss') },
    });
    expect(res.status).toBe(200);
  });

  it('allows a user on the TITANHUB_ADMIN_EMAILS alias allowlist', async () => {
    process.env.TITANHUB_ADMIN_EMAILS = 'operator';
    dbState.user = { username: 'operator', role: 'user' };
    const res = await buildApp().request('/api/plugins', {
      method: 'POST',
      headers: { Authorization: await bearer('user-op') },
    });
    expect(res.status).toBe(200);
  });

  it('forbids a token whose user no longer exists (403, fail closed)', async () => {
    dbState.user = null;
    const res = await buildApp().request('/api/plugins', {
      method: 'POST',
      headers: { Authorization: await bearer('ghost') },
    });
    expect(res.status).toBe(403);
  });
});

describe('requirePluginAdmin (desktop local mode)', () => {
  const LOCAL_TOKEN = 'l'.repeat(50);

  beforeEach(() => {
    dbState.user = null; // no cloud user exists at all in desktop mode
    process.env.TITANHUB_DESKTOP = '1';
    process.env.TITANHUB_LOCAL_TOKEN = LOCAL_TOKEN;
    initLocalSession();
  });

  afterEach(() => {
    resetLocalSession();
    delete process.env.TITANHUB_DESKTOP;
    delete process.env.TITANHUB_LOCAL_TOKEN;
  });

  it('lets the desktop local session manage its own plugins (no admin lockout)', async () => {
    const res = await buildApp().request('/api/plugins', {
      method: 'POST',
      headers: { Authorization: `Bearer ${LOCAL_TOKEN}` },
    });
    expect(res.status).toBe(200);
  });
});

describe('isAdminUsername', () => {
  afterEach(() => {
    delete process.env.TITANHUB_ADMIN_USERNAMES;
    delete process.env.TITANHUB_ADMIN_EMAILS;
  });

  it('matches case-insensitively and trims whitespace', () => {
    process.env.TITANHUB_ADMIN_USERNAMES = '  Boss ,alice ';
    expect(isAdminUsername('boss')).toBe(true);
    expect(isAdminUsername('ALICE')).toBe(true);
    expect(isAdminUsername('mallory')).toBe(false);
    expect(isAdminUsername('')).toBe(false);
    expect(isAdminUsername(null)).toBe(false);
  });
});
