import { beforeAll, afterAll, describe, expect, it, vi } from 'vitest';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import pg from 'pg';
import { Hono } from 'hono';

const testUrl = process.env.TITANHUB_TEST_DATABASE_URL;
const migrationRoot = path.resolve(__dirname, '../db/migrations');

// Only runs against an explicitly configured test PostgreSQL instance.
// A random database ensures the test never mutates existing application data.
describe.skipIf(!testUrl)('Cloud sync: real PostgreSQL schema upgrade and authenticated API', () => {
  const dbName = 'titanhub_sync_test_' + crypto.randomBytes(6).toString('hex');
  let admin: pg.Pool | undefined;
  let fixture: pg.Pool | undefined;
  let dbModule: typeof import('../db/db') | undefined;
  let app: Hono;
  let signToken: typeof import('../auth/jwt').signUserToken;
  let alice: string;
  let bob: string;

  async function applyMigration(file: string) {
    const client = await fixture!.connect();
    try {
      await client.query('BEGIN');
      await client.query(readFileSync(path.join(migrationRoot, file), 'utf8'));
      await client.query('COMMIT');
    } catch (error) {
      await client.query('ROLLBACK');
      throw error;
    } finally { client.release(); }
  }

  beforeAll(async () => {
    admin = new pg.Pool({ connectionString: testUrl });
    await admin.query(`CREATE DATABASE "${dbName}"`);
    const url = new URL(testUrl!);
    url.pathname = '/' + dbName;
    fixture = new pg.Pool({ connectionString: url.toString() });
    const journal = JSON.parse(readFileSync(path.join(migrationRoot, 'meta/_journal.json'), 'utf8'));
    const entries = journal.entries as { idx: number; tag: string }[];
    for (const { tag } of entries.filter(entry => entry.idx < 4)) await applyMigration(tag + '.sql');
    alice = (await fixture.query("INSERT INTO users (username) VALUES ('alice') RETURNING id")).rows[0].id;
    bob = (await fixture.query("INSERT INTO users (username) VALUES ('bob') RETURNING id")).rows[0].id;
    // Fixtures mimic data that could exist when no unique constraint existed.
    await fixture.query(
      `INSERT INTO tracking (user_id, media_type, plugin_id, media_id, progress, updated_at)
        VALUES ($1, 'anime', 'a', 'same', .2, '2026-01-01'),
               ($1, 'anime', 'a', 'same', .6, '2026-01-02'),
               ($1, 'anime', 'b', 'same', .3, '2026-01-01')`, [alice],
    );
    await fixture.query(
      `INSERT INTO favorites (user_id, media_type, plugin_id, media_id)
        VALUES ($1, 'anime', 'a', 'same'), ($1, 'anime', 'a', 'same'), ($1, 'manga', 'a', 'same')`, [alice],
    );
    for (const { tag } of entries.filter(entry => entry.idx >= 4)) await applyMigration(tag + '.sql');

    vi.stubEnv('DATABASE_URL', url.toString());
    vi.stubEnv('TITANHUB_USE_SQLITE', undefined);
    vi.stubEnv('TITANHUB_DESKTOP', undefined);
    vi.stubEnv('JWT_SECRET', crypto.randomBytes(32).toString('hex'));
    dbModule = await import('../db/db');
    signToken = (await import('../auth/jwt')).signUserToken;
    app = new Hono();
    app.route('/api/sync', (await import('./sync')).default);
    app.route('/api/history', (await import('./history')).default);
  }, 30000);

  afterAll(async () => {
    try {
      await dbModule?.pool.end();
      await fixture?.end();
      if (admin) await admin.query(`DROP DATABASE IF EXISTS "${dbName}"`);
    } finally {
      await admin?.end();
      vi.unstubAllEnvs();
    }
  });

  async function request(userId: string, route: string, body?: unknown) {
    const response = await app.request(route, {
      method: body === undefined ? 'GET' : 'POST',
      headers: { Authorization: 'Bearer ' + await signToken(userId), 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    expect(response.status).toBe(200);
    return await response.json() as any;
  }

  it('preserves the newest progress and archives exact old duplicates without mixing media keys', async () => {
    const tracking = await request(alice, '/api/sync/tracking');
    expect(tracking.tracking).toHaveLength(2);
    expect(tracking.tracking.find((row: any) => row.pluginId === 'a').progress).toBeCloseTo(.6);
    const fav = await request(alice, '/api/sync/favorites');
    expect(fav.favorites).toHaveLength(2);
    const recovery = await fixture!.query('SELECT source_table, original_row FROM sync_identity_conflicts');
    expect(recovery.rows).toHaveLength(2);
    expect(recovery.rows.find(row => row.source_table === 'tracking').original_row.progress).toBeCloseTo(.2);
  });

  it('supports repeated tracking keys, old remote revisions, independent types and users', async () => {
    const key = { mediaType: 'anime', pluginId: 'a', mediaId: 'same' };
    const forward = await request(alice, '/api/sync/tracking', { tracking: [
      { ...key, updatedAt: '2026-02-01T00:00:01Z', progress: .9, position: 900 },
      { ...key, updatedAt: '2026-02-01T00:00:00Z', progress: .8 },
      { ...key, mediaType: 'manga', updatedAt: '2026-02-01T00:00:00Z', progress: .4 },
    ] });
    expect(forward.tracking).toHaveLength(3);
    const older = await request(alice, '/api/sync/tracking', { tracking: [{ ...key, updatedAt: '2026-01-31T00:00:00Z', progress: .1 }] });
    expect(older.tracking.find((row: any) => row.mediaType === 'anime' && row.pluginId === 'a')).toMatchObject({ progress: .9, position: 900 });
    expect((await request(bob, '/api/sync/tracking')).tracking).toEqual([]);
  });

  it('uses full favorite identity and last edit in a batch, isolates history keys', async () => {
    const key = { mediaType: 'anime', pluginId: 'a', mediaId: 'same' };
    const added = await request(alice, '/api/sync/favorites', { favorites: [
      { ...key, pluginId: 'b' },
      { ...key, isDeleted: false },
      { ...key, isDeleted: true },
    ] });
    const keys = added.favorites.map((row: any) => [row.mediaType, row.pluginId, row.mediaId].join('/')).sort();
    expect(keys).toEqual(['anime/b/same', 'manga/a/same']);
    expect((await request(bob, '/api/sync/favorites')).favorites).toEqual([]);
    await request(alice, '/api/history', { ...key, chapterId: 'ep-1', progress: .2 });
    await request(alice, '/api/history', { ...key, pluginId: 'b', chapterId: 'ep-1', progress: .3 });
    await request(alice, '/api/history', { ...key, mediaType: 'manga', chapterId: 'ep-1', progress: .4 });
    expect((await request(alice, '/api/history')).history).toHaveLength(3);
  });

  it('does not return a successful plugin save or modify its cache on database rejection', async () => {
    const plugin = { id: 'persisted-fixture', name: 'Durable', types: ['anime' as const], code: 'old', version: '1', isActive: true };
    await dbModule!.savePlugin(plugin);
    await expect(dbModule!.savePlugin({ ...plugin, name: 'x'.repeat(256), code: 'new' })).rejects.toThrow('durably saved');
    expect(await dbModule!.getPlugin(plugin.id)).toMatchObject({ name: 'Durable', code: 'old' });
    await expect(dbModule!.savePlugin({ ...plugin, id: 'ghost-fixture', name: 'x'.repeat(256) })).rejects.toThrow('durably saved');
    expect(await dbModule!.getPlugin('ghost-fixture')).toBeNull();
    expect((await fixture!.query("SELECT code FROM plugins WHERE identifier = 'persisted-fixture'")).rows[0].code).toBe('old');
  });
});
