import { Hono } from 'hono';
import { createHash } from 'crypto';
import { db, isDesktopDb } from '../db/db';
import { danmaku } from '../db/schema';
import { getSqliteStorage } from '../db/sqlite';
import { sqliteInsertDanmaku, sqliteListDanmaku } from '../db/sqlite/danmaku';
import { eq, and, asc, sql } from 'drizzle-orm';
import { requireAuth } from '../auth/jwt';
import { createMiddleware } from 'hono/factory';

type Env = { Variables: { userId: string } };

const danmakuRoutes = new Hono<Env>();

// Cloud comments remain public; comments on a personal local database require
// the launch capability (or a valid JWT for explicit SQLite test/dev mode).
export const requireLocalDanmakuAuth = createMiddleware<Env>(async (c, next) => {
  if (isDesktopDb()) return requireAuth(c, next);
  await next();
});

function toClientComment(row: typeof danmaku.$inferSelect) {
  return { id: `danmaku-${row.id}`, text: row.content, time: row.timeOffset, color: row.color };
}

function validIdentifier(value: unknown, max: number): value is string {
  return typeof value === 'string' && value.trim().length > 0 && value.length <= max;
}

// GET is read-only; historical simulated comments are deliberately excluded,
// not deleted, so migration does not destroy existing data.
danmakuRoutes.get('/:pluginId/:mediaId/:chapterId', requireLocalDanmakuAuth, async (c) => {
  const key = c.req.param();
  try {
    if (isDesktopDb()) {
      return c.json({ comments: sqliteListDanmaku(await getSqliteStorage(), key) });
    }
    const rows = await db
      .select()
      .from(danmaku)
      .where(and(
        eq(danmaku.pluginId, key.pluginId),
        eq(danmaku.mediaId, key.mediaId),
        eq(danmaku.episode, key.chapterId),
        sql`${danmaku.userHash} IS DISTINCT FROM 'seed'`
      ))
      .orderBy(asc(danmaku.timeOffset), asc(danmaku.id))
      .limit(1000);
    return c.json({ comments: rows.map(toClientComment) });
  } catch (err: any) {
    return c.json({ error: err.message || String(err) }, 500);
  }
});

danmakuRoutes.post('/', requireAuth, async (c) => {
  let body: Record<string, unknown>;
  try {
    body = await c.req.json();
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error('Invalid body');
  } catch {
    return c.json({ error: 'Invalid JSON body.' }, 400);
  }
  const { pluginId, mediaId, chapterId, time, text, color = '#FFFFFF' } = body;
  // Local SQLite accepts URL-shaped IDs from source adapters. The cloud
  // schema has existing length bounds which still need to be respected.
  const local = isDesktopDb();
  if (!validIdentifier(pluginId, 255) || !validIdentifier(mediaId, local ? 4096 : 255) ||
      !validIdentifier(chapterId, local ? 4096 : 64) || typeof time !== 'number' ||
      !Number.isFinite(time) || time < 0 || time > 7 * 24 * 3600) {
    return c.json({ error: 'Invalid pluginId, mediaId, chapterId or time.' }, 400);
  }
  const content = typeof text === 'string' ? text.trim() : '';
  if (!content || content.length > 100) {
    return c.json({ error: 'Comment must be 1-100 characters.' }, 400);
  }
  if (typeof color !== 'string' || !/^#[0-9A-Fa-f]{6}$/.test(color)) {
    return c.json({ error: 'Color must be a hex value like #FFFFFF.' }, 400);
  }
  try {
    const userHash = createHash('sha256').update(c.get('userId')).digest('hex').slice(0, 32);
    if (isDesktopDb()) {
      const comment = sqliteInsertDanmaku(await getSqliteStorage(), { pluginId, mediaId, chapterId }, { text: content, time, color, userHash });
      return c.json({ success: true, comment });
    }
    const [inserted] = await db.insert(danmaku).values({
      pluginId, mediaId, episode: chapterId, timeOffset: time, content, color, userHash,
    }).returning();
    return c.json({ success: true, comment: toClientComment(inserted) });
  } catch (err: any) {
    return c.json({ error: err.message || String(err) }, 500);
  }
});

export default danmakuRoutes;
