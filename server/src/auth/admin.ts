import { createMiddleware } from 'hono/factory';
import { eq } from 'drizzle-orm';
import { db } from '../db/db';
import { users } from '../db/schema';
import { isDesktopAuthMode } from './local-session';

/**
 * Plugin administration gate (cloud deployments).
 *
 * Background: the plugin write endpoints (install / overwrite / enable /
 * disable / delete) mutate the GLOBAL plugin set shared by every user of a
 * cloud deployment, but historically they only required any valid login
 * (requireAuth). Any registered account could therefore tamper with plugins
 * for everyone. Reads stay available to any logged-in user; writes now
 * require an admin.
 *
 * Who is an admin?
 * - Accounts whose `users.role` is 'admin', and
 * - accounts whose username appears in the operator allowlist env vars
 *   TITANHUB_ADMIN_USERNAMES or TITANHUB_ADMIN_EMAILS (comma-separated,
 *   case-insensitive). Titanhub accounts are username-based (there is no
 *   email column), so both variables list *usernames*; the EMAILS name is
 *   accepted as an alias for operators who think in those terms. Matching
 *   accounts are promoted to role='admin' at register/login time
 *   (see routes/auth.ts), and the allowlist is also honoured directly here
 *   so a freshly listed account works even before its next login.
 *
 * Desktop mode: when the server runs as the desktop app's local backend
 * (TITANHUB_DESKTOP=1), requests already carry the local launch capability
 * token verified by requireAuth, and the deployment is single-user by
 * construction — the gate passes so the desktop app can keep managing its
 * own plugins.
 */

type AuthEnv = { Variables: { userId: string } };

export function adminAllowlist(env: NodeJS.ProcessEnv = process.env): Set<string> {
  const names = new Set<string>();
  for (const key of ['TITANHUB_ADMIN_USERNAMES', 'TITANHUB_ADMIN_EMAILS']) {
    const raw = env[key];
    if (!raw) continue;
    for (const part of raw.split(',')) {
      const name = part.trim().toLowerCase();
      if (name) names.add(name);
    }
  }
  return names;
}

export function isAdminUsername(
  username: string | null | undefined,
  env: NodeJS.ProcessEnv = process.env
): boolean {
  if (!username) return false;
  return adminAllowlist(env).has(username.trim().toLowerCase());
}

export async function isAdminUser(userId: string): Promise<boolean> {
  const [user] = await db
    .select({ username: users.username, role: users.role })
    .from(users)
    .where(eq(users.id, userId))
    .limit(1);
  if (!user) return false;
  return user.role === 'admin' || isAdminUsername(user.username);
}

/**
 * Middleware to run AFTER requireAuth on plugin write endpoints.
 * Unauthenticated requests never reach this (requireAuth answers 401);
 * authenticated non-admins get 403 in cloud mode.
 */
export const requirePluginAdmin = createMiddleware<AuthEnv>(async (c, next) => {
  if (isDesktopAuthMode()) {
    await next();
    return;
  }

  let admin = false;
  try {
    admin = await isAdminUser(c.get('userId'));
  } catch (err) {
    // Fail closed: an authorization gate must not open up when its
    // backing store is unreachable.
    console.error('[auth] Admin check failed, denying plugin write:', err);
    admin = false;
  }

  if (!admin) {
    return c.json({ error: 'Forbidden. Plugin administration requires an admin account.' }, 403);
  }

  await next();
});
