import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import {
  cacheMediaInfo,
  clearMediaInfoCache,
  getAllCachedMediaInfo,
  getCachedMediaInfo,
} from './media-info-cache';
import { mediaKey } from '@/stores/syncStore';

class MemoryStorage {
  private data = new Map<string, string>();
  getItem(key: string) {
    return this.data.has(key) ? this.data.get(key)! : null;
  }
  setItem(key: string, value: string) {
    this.data.set(key, value);
  }
  removeItem(key: string) {
    this.data.delete(key);
  }
}

const ref = { mediaType: 'anime' as const, pluginId: 'plugin-a', mediaId: 'media-1' };

describe('media-info-cache', () => {
  beforeEach(() => {
    vi.stubGlobal('window', { localStorage: new MemoryStorage() });
    clearMediaInfoCache();
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('returns null / empty map when nothing is cached', () => {
    expect(getCachedMediaInfo(ref)).toBeNull();
    expect(getAllCachedMediaInfo()).toEqual({});
  });

  it('round-trips a title/cover snapshot keyed by media identity', () => {
    cacheMediaInfo(ref, { title: '葬送的芙莉莲', cover: 'https://lain.bgm.tv/cover.jpg' });
    expect(getCachedMediaInfo(ref)).toEqual({ title: '葬送的芙莉莲', cover: 'https://lain.bgm.tv/cover.jpg' });

    const all = getAllCachedMediaInfo();
    expect(all[mediaKey(ref)]).toEqual({ title: '葬送的芙莉莲', cover: 'https://lain.bgm.tv/cover.jpg' });

    // A different plugin or media type is a different entry.
    expect(getCachedMediaInfo({ ...ref, pluginId: 'plugin-b' })).toBeNull();
    expect(getCachedMediaInfo({ ...ref, mediaType: 'manga' })).toBeNull();
  });

  it('keeps the newest snapshot when the same item is cached again', () => {
    cacheMediaInfo(ref, { title: '旧标题', cover: '' });
    cacheMediaInfo(ref, { title: '新标题', cover: 'https://example.com/new.jpg' });
    expect(getCachedMediaInfo(ref)).toEqual({ title: '新标题', cover: 'https://example.com/new.jpg' });
  });

  it('ignores snapshots without a title and survives corrupted storage', () => {
    cacheMediaInfo(ref, { title: '', cover: 'https://example.com/x.jpg' });
    expect(getCachedMediaInfo(ref)).toBeNull();

    window.localStorage.setItem('titanhub_media_info_v1', '{not json');
    expect(getCachedMediaInfo(ref)).toBeNull();
    expect(getAllCachedMediaInfo()).toEqual({});
  });
});
