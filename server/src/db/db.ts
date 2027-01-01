import { drizzle } from 'drizzle-orm/node-postgres';
import pg from 'pg';
import * as schema from './schema';
import { eq, sql } from 'drizzle-orm';
import {
  getSqliteStorage,
  sqliteGetPlugins,
  sqliteSavePlugin,
  sqliteSetPluginActive,
  sqliteDeletePlugin,
} from './sqlite';

export function isDesktopDb(): boolean {
  return process.env.TITANHUB_DESKTOP === '1' || process.env.TITANHUB_USE_SQLITE === '1';
}

if (
  process.env.NODE_ENV === 'production' &&
  !process.env.DATABASE_URL &&
  !isDesktopDb()
) {
  throw new Error(
    '[FATAL] DATABASE_URL environment variable is missing in production environment!'
  );
}

const connectionString =
  process.env.DATABASE_URL || 'postgresql://postgres:password123@localhost:5432/titanhub';
export const pool = new pg.Pool({ connectionString });
if (isDesktopDb()) {
  pool.on('error', () => {
    // Suppress unhandled errors from dummy pg pool when running in SQLite desktop mode
  });
}
export const db = drizzle(pool, { schema });

export interface DBPlugin {
  id: string;
  identifier?: string;
  name: string;
  version: string;
  types: ('anime' | 'manga' | 'novel' | 'movie')[];
  author?: string;
  code: string;
  isBuiltin?: boolean;
  installCount?: number;
  isActive: boolean;
  createdAt?: string;
}

// Memory cache for plugins to prevent database queries on every sandbox method execution
const pluginCache = new Map<string, DBPlugin>();
let isCacheLoaded = false;
let cacheLoad: Promise<void> | null = null;

async function ensureCacheLoaded() {
  if (isCacheLoaded) return;
  if (cacheLoad) return cacheLoad;

  cacheLoad = (async () => {
    try {
      const rows: DBPlugin[] = isDesktopDb()
        ? sqliteGetPlugins(await getSqliteStorage())
        : (await db.select().from(schema.plugins)).map(mapToDBPlugin);
      pluginCache.clear();
      for (const plugin of rows) pluginCache.set(plugin.id, plugin);
      isCacheLoaded = true;
      console.log(`[PluginCache] Loaded ${pluginCache.size} persisted plugins.`);
    } catch (error) {
      // Never mark an unsuccessful initial read as loaded. A later request
      // may retry when the database recovers; no synthetic success.
      throw new Error('Plugin storage is unavailable.', { cause: error });
    }
  })();
  try {
    await cacheLoad;
  } finally {
    cacheLoad = null;
  }
}

// Public plugin id is the human-readable identifier column; the uuid primary key stays internal
function mapToDBPlugin(row: typeof schema.plugins.$inferSelect): DBPlugin {
  return {
    id: row.identifier,
    identifier: row.identifier,
    name: row.name,
    version: row.version || '1.0.0',
    types: (row.types ? row.types.split(',') : []) as any,
    author: row.author || undefined,
    code: row.code,
    isBuiltin: row.isBuiltin,
    installCount: row.installCount,
    isActive: row.isActive,
    createdAt: row.createdAt.toISOString(),
  };
}

export async function getPlugins(): Promise<DBPlugin[]> {
  await ensureCacheLoaded();
  return Array.from(pluginCache.values());
}

export async function getPlugin(id: string): Promise<DBPlugin | null> {
  await ensureCacheLoaded();
  return pluginCache.get(id) || null;
}

export async function savePlugin(
  plugin: Omit<DBPlugin, 'createdAt'> & { id?: string }
): Promise<DBPlugin> {
  await ensureCacheLoaded();
  const typesString = plugin.types ? plugin.types.join(',') : '';
  const identifier = plugin.identifier || plugin.id || 'unknown';

  try {
    if (isDesktopDb()) {
      const storage = await getSqliteStorage();
      const saved = sqliteSavePlugin(storage, plugin);
      pluginCache.set(saved.id, saved);
      return saved;
    }

    // Use the durable database as the source of truth, not cache contents.
    // The unique identifier makes concurrent installs an atomic upsert.
    const [row] = await db.insert(schema.plugins).values({
      identifier,
      name: plugin.name,
      version: plugin.version || '1.0.0',
      types: typesString,
      author: plugin.author,
      code: plugin.code,
      isActive: plugin.isActive ?? true,
      isBuiltin: plugin.isBuiltin ?? false,
      installCount: plugin.installCount ?? 0,
    }).onConflictDoUpdate({
      target: schema.plugins.identifier,
      set: {
        name: plugin.name,
        version: plugin.version || '1.0.0',
        types: typesString,
        author: plugin.author,
        code: plugin.code,
        // Re-seeding a built-in source must not enable one disabled by a user.
        isActive: plugin.isBuiltin
          ? sql`CASE WHEN ${schema.plugins.isBuiltin} THEN ${schema.plugins.isActive} ELSE EXCLUDED.is_active END`
          : plugin.isActive ?? true,
        isBuiltin: plugin.isBuiltin,
        installCount: plugin.installCount,
      },
    }).returning();
    if (!row) throw new Error('No persisted plugin returned.');
    const saved = mapToDBPlugin(row);
    pluginCache.set(saved.id, saved);
    return saved;
  } catch (error) {
    // Callers must receive a failure, and the previous durable cache must
    // stay intact; runtime-only plugins would disappear on restart.
    throw new Error('Plugin could not be durably saved.', { cause: error });
  }

}

export async function setPluginActive(id: string, isActive: boolean): Promise<DBPlugin | null> {
  if (isDesktopDb()) {
    const storage = await getSqliteStorage();
    const updated = sqliteSetPluginActive(storage, id, isActive);
    if (updated) {
      pluginCache.set(updated.id, updated as DBPlugin);
    }
    return updated as DBPlugin | null;
  }

  const rows = await db
    .update(schema.plugins)
    .set({ isActive })
    .where(eq(schema.plugins.identifier, id))
    .returning();
  if (rows.length === 0) return null;
  const updated = mapToDBPlugin(rows[0]);
  pluginCache.set(updated.id, updated);
  return updated;
}

export async function deletePlugin(id: string): Promise<boolean> {
  if (isDesktopDb()) {
    const storage = await getSqliteStorage();
    const ok = sqliteDeletePlugin(storage, id);
    if (ok) {
      pluginCache.delete(id);
    }
    return ok;
  }

  const result = await db
    .delete(schema.plugins)
    .where(eq(schema.plugins.identifier, id))
    .returning();
  if (result.length > 0) {
    pluginCache.delete(id);
    return true;
  }
  return false;
}

