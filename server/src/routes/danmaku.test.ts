import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { Hono } from 'hono';
import danmakuRoutes from './danmaku';
import danmakuEnhanced from './danmaku-enhanced';
import { getSqliteStorage, resetSqliteStorage } from '../db/sqlite';
import { initLocalSession, resetLocalSession } from '../auth/local-session';

interface DanmakuComment {
  id: string;
  text: string;
  time: number;
  color: string;
}

interface DanmakuListResponse {
  comments: DanmakuComment[];
}

interface DanmakuCreateResponse {
  success: boolean;
  comment: DanmakuComment;
}

interface DanmakuStatsResponse {
  total: number;
  activeUsers: number;
  colorDistribution: Record<string, number>;
  topComments: { text: string; count: number }[];
  hotMoments: { startTime: number; endTime: number; density: number; label?: string }[];
  computedAt?: string;
}

interface DanmakuHotspotsResponse {
  hotspots: { position: number; intensity: number; time: number }[];
  maxTime: number;
}

async function readJson<T>(response: Response): Promise<T> {
  return (await response.json()) as T;
}

const app = new Hono();
app.route('/api/danmaku', danmakuRoutes);
app.route('/api/danmaku', danmakuEnhanced);

describe('desktop-local danmaku API', () => {
  let tmp: string;
  let token: string;
  const key = { pluginId: 'fixture-a', mediaId: 'same-id', chapterId: 'episode-1' };
  const episode = `/api/danmaku/${key.pluginId}/${key.mediaId}/${key.chapterId}`;
  const enhanced = (kind: string) => `/api/danmaku/${kind}/${key.pluginId}/${key.mediaId}/${key.chapterId}`;
  function auth() { return { Authorization: `Bearer ${token}` }; }
  function post(body: unknown, headers: Record<string, string> = auth()) {
    return app.request('/api/danmaku', {
      method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body),
    });
  }

  beforeEach(async () => {
    tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'titanhub-danmaku-'));
    token = crypto.randomBytes(32).toString('base64url');
    vi.stubEnv('TITANHUB_SQLITE_PATH', path.join(tmp, 'db.sqlite'));
    vi.stubEnv('TITANHUB_DESKTOP', '1');
    initLocalSession({ TITANHUB_DESKTOP: '1', TITANHUB_LOCAL_TOKEN: token });
    await getSqliteStorage();
  });

  afterEach(() => {
    resetSqliteStorage();
    resetLocalSession();
    vi.unstubAllEnvs();
    fs.rmSync(tmp, { recursive: true, force: true });
  });

  it('requires the local session for reads, statistics and writes', async () => {
    for (const url of [episode, enhanced('stats'), enhanced('hotspots')]) {
      expect((await app.request(url)).status).toBe(401);
      expect((await app.request(url, { headers: { Authorization: 'Bearer wrong' } })).status).toBe(401);
    }
    expect((await post({ ...key, time: 5, text: 'real' }, {})).status).toBe(401);
  });

  it('empty GET does not synthesize comments; legacy seed remains stored but invisible', async () => {
    const storage = await getSqliteStorage();
    const response = await app.request(episode, { headers: auth() });
    expect(await readJson<DanmakuListResponse>(response)).toEqual({ comments: [] });
    expect(storage.queryOne<{ n: number }>('SELECT COUNT(*) AS n FROM danmaku')?.n).toBe(0);
    storage.run(
      'INSERT INTO danmaku (plugin_id, media_id, episode, time_offset, content, user_hash, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [key.pluginId, key.mediaId, key.chapterId, 15, 'fake legacy', 'seed', new Date().toISOString()]
    );
    expect(await readJson<DanmakuListResponse>(await app.request(episode, { headers: auth() }))).toEqual({ comments: [] });
    expect((await readJson<DanmakuStatsResponse>(await app.request(enhanced('stats'), { headers: auth() }))).total).toBe(0);
    expect(await readJson<DanmakuHotspotsResponse>(await app.request(enhanced('hotspots'), { headers: auth() }))).toEqual({ hotspots: [], maxTime: 600 });
    expect(storage.queryOne<{ n: number }>('SELECT COUNT(*) AS n FROM danmaku')?.n).toBe(1);
  });

  it('writes real comments to SQLite, uses full episode key, and survives reopening', async () => {
    // Insert a historical seed in the same episode as five actual posts.
    const storage = await getSqliteStorage();
    storage.run('INSERT INTO danmaku (plugin_id, media_id, episode, time_offset, content, user_hash, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [key.pluginId, key.mediaId, key.chapterId, 12, 'legacy mock', 'seed', new Date().toISOString()]);
    const sent: DanmakuComment[] = [];
    for (let i = 0; i < 5; i++) {
      const res = await post({ ...key, time: 10 + i, text: ' genuine ', color: '#FFFF33' });
      expect(res.status).toBe(200);
      sent.push((await readJson<DanmakuCreateResponse>(res)).comment);
    }
    expect((await post({ ...key, pluginId: 'another-source', time: 10, text: 'different' })).status).toBe(200);
    resetSqliteStorage();
    await getSqliteStorage();
    const list = await readJson<DanmakuListResponse>(await app.request(episode, { headers: auth() }));
    expect(list.comments).toEqual(sent);
    expect(list.comments[0]).toMatchObject({ text: 'genuine', time: 10, color: '#FFFF33' });
    const stats = await readJson<DanmakuStatsResponse>(await app.request(enhanced('stats'), { headers: auth() }));
    expect(stats).toMatchObject({
      total: 5, activeUsers: 1, colorDistribution: { '#FFFF33': 5 },
      topComments: [{ text: 'genuine', count: 5 }],
      hotMoments: [{ startTime: 0, endTime: 30, density: 5 }],
    });
    expect(await readJson<DanmakuHotspotsResponse>(await app.request(enhanced('hotspots'), { headers: auth() })))
      .toEqual({ hotspots: [{ position: 10 / 600, intensity: 1, time: 10 }], maxTime: 600 });
  });

  it('invalid comment data returns 400 without writing', async () => {
    for (const invalid of [
      { ...key, time: -1, text: 'a' },
      { ...key, time: 1e20, text: 'a' },
      { ...key, time: 5, text: {} },
      { ...key, time: 5, text: 'x'.repeat(101) },
      { ...key, time: 5, text: 'a', color: 123 },
    ]) {
      expect((await post(invalid)).status).toBe(400);
    }
    expect(await readJson<DanmakuListResponse>(await app.request(episode, { headers: auth() }))).toEqual({ comments: [] });
  });
});
