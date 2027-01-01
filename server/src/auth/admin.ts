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
 * Cloud admin roles are assigned out of band by a trusted operator. A public
 * registration username is not proof of identity, even if it matches a
 * previously configured username or email. Never authorize by such a name.
 *
 * Desktop mode: when the server runs as the desktop app's local backend
 * (TITANHUB_DESKTOP=1), requests already carry the local launch capability
 * token verified by requireAuth, and the deployment is single-user by
 * construction — the gate passes so the desktop app can keep managing its
 * own plugins.
 */

type AuthEnv = { Variables: { userId: string } };

export async function isAdminUser(userId: string): Promise<boolean> {
  const [user] = await db
    .select({ role: users.role })
    .from(users)
    .where(eq(users.id, userId))
    .limit(1);
  if (!user) return false;
  return user.role === 'admin';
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
