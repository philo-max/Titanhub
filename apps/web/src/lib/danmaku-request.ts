import { API_BASE } from './config';
import { desktopBridge } from './local-session';
import { resolveCredentials, useLocalSessionStore } from '@/stores/localSessionStore';
import type { DanmakuComment } from '@/components/DanmakuLayer';

interface EpisodeKey {
  pluginId: string;
  mediaId: string;
  chapterId: string;
}

const episodePath = (key: EpisodeKey) =>
  [key.pluginId, key.mediaId, key.chapterId].map(encodeURIComponent).join('/');

async function request(path: string, init?: RequestInit) {
  const local = !!desktopBridge();
  if (local && !(await useLocalSessionStore.getState().initialize())) {
    throw new Error(useLocalSessionStore.getState().error || '本地会话初始化失败，请重试。');
  }
  const privateRequest = local || init?.method === 'POST';
  const credentials = privateRequest ? resolveCredentials() : null;
  if (privateRequest && !credentials) throw new Error(local ? '本地会话不可用，请重试。' : '请先登录后再发送弹幕。');
  const headers = new Headers(init?.headers);
  if (credentials) headers.set('Authorization', `Bearer ${credentials.token}`);
  const response = await fetch(`${credentials?.apiBase ?? API_BASE}${path}`, {
    ...init, headers, redirect: 'error',
  });
  const data = await response.json();
  if (!response.ok || data.error) throw new Error(data.error || '弹幕请求失败，请重试。');
  return data;
}

export async function fetchDanmaku(key: EpisodeKey, signal?: AbortSignal): Promise<DanmakuComment[]> {
  const data = await request(`/api/danmaku/${episodePath(key)}`, { signal });
  return Array.isArray(data.comments) ? data.comments : [];
}

export async function fetchDanmakuHotspots(key: EpisodeKey, signal?: AbortSignal): Promise<{ position: number; intensity: number; time: number }[]> {
  const data = await request(`/api/danmaku/hotspots/${episodePath(key)}`, { signal });
  return Array.isArray(data.hotspots) ? data.hotspots : [];
}

export async function sendDanmaku(key: EpisodeKey, text: string, time: number): Promise<DanmakuComment> {
  const data = await request('/api/danmaku', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ ...key, time, text, color: '#FFFF33' }),
  });
  if (data.success !== true || !data.comment) throw new Error('弹幕保存未确认，请重试。');
  return data.comment;
}
