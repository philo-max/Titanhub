import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { fetchDanmaku, fetchDanmakuHotspots, sendDanmaku } from './danmaku-request';
import { useLocalSessionStore } from '@/stores/localSessionStore';
import { useAuthStore } from '@/stores/authStore';

const session = { apiBase: 'http://127.0.0.1:3788', token: 'L'.repeat(43) };
const key = { pluginId: 'fixture', mediaId: 'id', chapterId: 'ep-1/part' };
const comment = { id: 'danmaku-1', time: 5, text: 'hello', color: '#FFFF33' };

describe('danmaku transport', () => {
  const fetchMock = vi.fn(async (_url: string, _options: RequestInit) => new Response(JSON.stringify({ success: true, comment, comments: [comment], hotspots: [] })));
  beforeEach(() => {
    useLocalSessionStore.setState({ status: 'idle', session: null, error: null });
    useAuthStore.setState({ token: 'cloud-token', user: { id: 'cloud', username: 'cloud' } });
    fetchMock.mockClear();
    vi.stubGlobal('fetch', fetchMock);
  });
  afterEach(() => vi.unstubAllGlobals());

  it('uses only the trusted desktop session for all reads and writes, and returns confirmed comments', async () => {
    vi.stubGlobal('window', { titanhubDesktop: { isDesktop: true, apiBase: session.apiBase, getLocalSession: async () => session } });
    expect(await fetchDanmaku(key)).toEqual([comment]);
    await fetchDanmakuHotspots(key);
    expect(await sendDanmaku(key, 'hello', 5)).toEqual(comment);
    for (const [url, init] of fetchMock.mock.calls) {
      expect(url).toMatch(/^http:\/\/127\.0\.0\.1:3788\/api\/danmaku/);
      expect(new Headers(init.headers).get('Authorization')).toBe(`Bearer ${session.token}`);
      expect(init.redirect).toBe('error');
    }
    expect(fetchMock.mock.calls[0][0]).toContain('ep-1%2Fpart');
  });

  it('never falls back to cloud when local session unavailable', async () => {
    vi.stubGlobal('window', { titanhubDesktop: { isDesktop: true, getLocalSession: async () => { throw new Error('offline'); } } });
    await expect(fetchDanmaku(key)).rejects.toThrow('offline');
    await expect(sendDanmaku(key, 'hello', 5)).rejects.toThrow('offline');
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('browser public reads do not attach credentials; writes require login and propagate failure', async () => {
    vi.stubGlobal('window', { location: new URL('http://127.0.0.1:3000/') });
    await fetchDanmaku(key);
    expect(new Headers(fetchMock.mock.calls[0][1].headers).get('Authorization')).toBeNull();
    fetchMock.mockResolvedValueOnce(new Response(JSON.stringify({ error: 'save failed' }), { status: 500 }));
    await expect(sendDanmaku(key, 'hello', 5)).rejects.toThrow('save failed');
    expect(new Headers(fetchMock.mock.calls[1][1].headers).get('Authorization')).toBe('Bearer cloud-token');
    useAuthStore.setState({ token: null, user: null });
    await expect(sendDanmaku(key, 'hello', 5)).rejects.toThrow(/登录/);
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });
});
