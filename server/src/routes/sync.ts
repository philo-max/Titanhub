import { Hono } from 'hono';
import { db, isDesktopDb } from '../db/db';
import { tracking, favorites, mediaTypeEnum, trackingStatusEnum } from '../db/schema';
import { eq, and, or, sql } from 'drizzle-orm';
import { requireAuth } from '../auth/jwt';
import { mediaKey } from '../sync/protocol';
import {
  getSqliteStorage,
  sqliteGetTracking,
  sqliteMergeTracking,
  sqliteGetFavorites,
  sqliteMergeFavorites,
} from '../db/sqlite';

type MediaIdentity = {
  mediaType: typeof mediaTypeEnum.enumValues[number];
  pluginId: string;
  mediaId: string;
};

function validMediaIdentity(value: unknown): value is MediaIdentity {
  if (!value || typeof value !== 'object') return false;
  const item = value as MediaIdentity;
  return mediaTypeEnum.enumValues.includes(item.mediaType)
    && typeof item.mediaId === 'string' && item.mediaId.length > 0 && item.mediaId.length <= 255
    && typeof item.pluginId === 'string' && item.pluginId.length > 0 && item.pluginId.length <= 255;
}

function chunks<T>(rows: T[]): T[][] {
  const groups: T[][] = [];
  for (let i = 0; i < rows.length; i += 500) groups.push(rows.slice(i, i + 500));
  return groups;
}

type Env = {
  Variables: {
    userId: string;
  };
};

const sync = new Hono<Env>();

// Apply Auth Middleware to all sync routes
sync.use('*', requireAuth);

// GET: Pull tracking logs
sync.get('/tracking', async (c) => {
  const userId = c.get('userId');
  try {
    if (isDesktopDb()) {
      const storage = await getSqliteStorage();
      return c.json({ success: true, tracking: sqliteGetTracking(storage, userId) });
    }
    const list = await db.select().from(tracking).where(eq(tracking.userId, userId));
    return c.json({ success: true, tracking: list });
  } catch (err: any) {
    return c.json({ error: err.message || String(err) }, 500);
  }
});

// POST: Push and merge tracking logs (Last-Write-Wins)
sync.post('/tracking', async (c) => {
  const userId = c.get('userId');
  try {
    const body = await c.req.json();
    const incomingLogs = body.tracking ?? [];
    if (!Array.isArray(incomingLogs)) return c.json({ error: 'tracking must be an array.' }, 400);

    // Desktop / local-first mode: persist into local SQLite instead of PostgreSQL
    if (isDesktopDb()) {
      const storage = await getSqliteStorage();
      const merged = sqliteMergeTracking(storage, userId, incomingLogs);
      return c.json({ success: true, tracking: merged });
    }

    // The same media key is used by the desktop/Flutter WebDAV protocol.
    // Collapse repeated keys within one request to avoid PostgreSQL attempting
    // to update the same conflict target twice. Newest timestamp wins.
    type TrackingRow = typeof tracking.$inferInsert;
    const latest = new Map<string, TrackingRow>();
    for (const item of incomingLogs) {
      if (!validMediaIdentity(item)) continue;
      const log = item as MediaIdentity & Partial<TrackingRow>;
      const updatedAt = log.updatedAt === undefined
        ? new Date() : new Date(log.updatedAt as unknown as string);
      if (!Number.isFinite(updatedAt.getTime())) return c.json({ error: 'Invalid updatedAt.' }, 400);
      const progress = log.progress ?? 0;
      const chapterNo = log.chapterNo ?? 0;
      const chapterId = log.chapterId ?? '';
      const status = log.status ?? 'watching';
      if (typeof progress !== 'number' || !Number.isFinite(progress) || progress < 0 || progress > 1
          || !Number.isInteger(chapterNo) || chapterNo < 0 || chapterNo > 2147483647
          || typeof chapterId !== 'string' || chapterId.length > 255
          || !trackingStatusEnum.enumValues.includes(status)) {
        return c.json({ error: 'Invalid tracking progress, chapter or status.' }, 400);
      }
      const position = log.position ?? null;
      if (position !== null && (typeof position !== 'number' || !Number.isFinite(position) || position < 0)) {
        return c.json({ error: 'Invalid tracking position.' }, 400);
      }
      const key = mediaKey(item);
      const old = latest.get(key);
      if (old && updatedAt.getTime() <= old.updatedAt!.getTime()) continue;
      latest.set(key, {
        userId, mediaType: item.mediaType, mediaId: item.mediaId, pluginId: item.pluginId,
        chapterNo, chapterId, progress, position, status, updatedAt,
      });
    }

    const updatedList = await db.transaction(async tx => {
      for (const batch of chunks([...latest.values()])) {
        await tx.insert(tracking).values(batch).onConflictDoUpdate({
          target: [tracking.userId, tracking.mediaType, tracking.pluginId, tracking.mediaId],
          set: {
            chapterNo: sql`EXCLUDED.chapter_no`,
            chapterId: sql`EXCLUDED.chapter_id`,
            progress: sql`EXCLUDED.progress`,
            position: sql`EXCLUDED.position`,
            status: sql`EXCLUDED.status`,
            updatedAt: sql`EXCLUDED.updated_at`,
          },
          where: sql`EXCLUDED.updated_at > ${tracking.updatedAt}`,
        });
      }
      return tx.select().from(tracking).where(eq(tracking.userId, userId));
    });
    return c.json({ success: true, tracking: updatedList });
  } catch (err: any) {
    return c.json({ error: err.message || String(err) }, 500);
  }
});

// GET: Pull bookmarks list
sync.get('/favorites', async (c) => {
  const userId = c.get('userId');
  try {
    if (isDesktopDb()) {
      const storage = await getSqliteStorage();
      return c.json({ success: true, favorites: sqliteGetFavorites(storage, userId) });
    }
    const list = await db.select().from(favorites).where(eq(favorites.userId, userId));
    return c.json({ success: true, favorites: list });
  } catch (err: any) {
    return c.json({ error: err.message || String(err) }, 500);
  }
});

// POST: Merge bookmarks list
sync.post('/favorites', async (c) => {
  const userId = c.get('userId');
  try {
    const body = await c.req.json();
    const incomingFavs = body.favorites ?? [];
    if (!Array.isArray(incomingFavs)) return c.json({ error: 'favorites must be an array.' }, 400);

    // Desktop / local-first mode: persist into local SQLite instead of PostgreSQL
    if (isDesktopDb()) {
      const storage = await getSqliteStorage();
      const merged = sqliteMergeFavorites(storage, userId, incomingFavs);
      return c.json({ success: true, favorites: merged });
    }

    // Last edit per full media key wins within the request, consistent with
    // sequential local mutations. Delete and insert atomically.
    const edits = new Map<string, MediaIdentity & { isDeleted: boolean }>();
    for (const item of incomingFavs) {
      if (!validMediaIdentity(item)) continue;
      const isDeleted = (item as MediaIdentity & { isDeleted?: unknown }).isDeleted;
      if (isDeleted !== undefined && typeof isDeleted !== 'boolean') {
        return c.json({ error: 'isDeleted must be a boolean.' }, 400);
      }
      edits.set(mediaKey(item), {
        mediaType: item.mediaType,
        pluginId: item.pluginId,
        mediaId: item.mediaId,
        isDeleted: isDeleted === true,
      });
    }
    const toDelete = [...edits.values()].filter(item => item.isDeleted);
    const toInsert = [...edits.values()].filter(item => !item.isDeleted).map(({ mediaId, pluginId, mediaType }) => ({
      userId, mediaId, pluginId, mediaType,
    }));

    const updatedList = await db.transaction(async tx => {
      for (const batch of chunks(toDelete)) {
        await tx.delete(favorites).where(and(
          eq(favorites.userId, userId),
          or(...batch.map(item => and(
            eq(favorites.mediaType, item.mediaType),
            eq(favorites.pluginId, item.pluginId),
            eq(favorites.mediaId, item.mediaId),
          ))),
        ));
      }
      for (const batch of chunks(toInsert)) {
        await tx.insert(favorites).values(batch).onConflictDoNothing({
          target: [favorites.userId, favorites.mediaType, favorites.pluginId, favorites.mediaId],
        });
      }
      return tx.select().from(favorites).where(eq(favorites.userId, userId));
    });
    return c.json({ success: true, favorites: updatedList });
  } catch (err: any) {
    return c.json({ error: err.message || String(err) }, 500);
  }
});

export default sync;
