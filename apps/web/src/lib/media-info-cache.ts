'use client';

import { mediaKey } from '@/stores/syncStore';

/**
 * Local snapshots of media title/cover, captured while the user browses
 * detail pages. The bookshelf (tracking/favorites) stores only ids in the
 * sync protocol, so without this cache it has to re-fetch every title/cover
 * from the plugin API and shows bare ids whenever a source is unavailable.
 *
 * This is a purely local, best-effort display cache: it is never synced and
 * does not change the tracking/favorites record shape.
 */

export interface MediaInfoSnapshot {
  title: string;
  cover: string;
}

interface StoredEntry extends MediaInfoSnapshot {
  updatedAt: number;
}

const STORAGE_KEY = 'titanhub_media_info_v1';
const MAX_ENTRIES = 600;

type MediaRef = {
  mediaType: 'anime' | 'manga' | 'novel' | 'movie';
  pluginId: string;
  mediaId: string;
};

function readStore(): Record<string, StoredEntry> {
  if (typeof window === 'undefined') return {};
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return {};
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return {};
    return parsed as Record<string, StoredEntry>;
  } catch {
    return {};
  }
}

function writeStore(store: Record<string, StoredEntry>): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(store));
  } catch {
    // Quota exceeded or storage unavailable: the cache is best-effort.
  }
}

/** Persist a title/cover snapshot for a media item (no-op without a title). */
export function cacheMediaInfo(ref: MediaRef, info: MediaInfoSnapshot): void {
  if (!info.title) return;
  const store = readStore();
  store[mediaKey(ref)] = { title: info.title, cover: info.cover || '', updatedAt: Date.now() };
  const keys = Object.keys(store);
  if (keys.length > MAX_ENTRIES) {
    keys
      .sort((a, b) => (store[a].updatedAt || 0) - (store[b].updatedAt || 0))
      .slice(0, keys.length - MAX_ENTRIES)
      .forEach((key) => delete store[key]);
  }
  writeStore(store);
}

/** Read one snapshot, or null when nothing was cached for the item. */
export function getCachedMediaInfo(ref: MediaRef): MediaInfoSnapshot | null {
  const entry = readStore()[mediaKey(ref)];
  return entry ? { title: entry.title, cover: entry.cover } : null;
}

/** Read every snapshot as a map keyed by mediaKey(), for list rendering. */
export function getAllCachedMediaInfo(): Record<string, MediaInfoSnapshot> {
  const store = readStore();
  const result: Record<string, MediaInfoSnapshot> = {};
  for (const [key, entry] of Object.entries(store)) {
    if (entry && typeof entry.title === 'string') {
      result[key] = { title: entry.title, cover: entry.cover || '' };
    }
  }
  return result;
}

export function clearMediaInfoCache(): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.removeItem(STORAGE_KEY);
  } catch {
    // ignore
  }
}
