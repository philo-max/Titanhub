'use client';

import React, { use, useEffect, useMemo, useState, useRef } from 'react';
import Link from 'next/link';
import SmartImage from '@/components/SmartImage';
import FavoriteButton from '@/components/FavoriteButton';
import { useRouter } from 'next/navigation';
import {
  animateDetailPageEntrance,
  animateDetailPageExitBack,
  animateDetailPageExitPlay,
} from '@/lib/animations';
import { ArrowLeft, Play, Calendar, User, Compass, HelpCircle, Loader2, Search, Tv, ChevronRight } from 'lucide-react';
import { API_BASE, recordMediaView } from '@/lib/config';
import { cacheMediaInfo } from '@/lib/media-info-cache';
import { playbackCache } from '@/lib/playbackCache';
import { cleanTitle } from '@/lib/source-fallback';
import type { Chapter } from '@titanhub/plugin-types';
import EpisodeSelector from '@/components/EpisodeSelector';
import { episodeLabel, episodeNumber, groupChapterLines, lineQuery } from '@/lib/chapter-groups';
import { useSyncStore } from '@/stores/syncStore';

interface Params {
  pluginId: string;
  mediaId: string;
}

interface MediaDetail {
  id: string;
  title: string;
  cover: string;
  description?: string;
  status?: string;
  author?: string;
  genres?: string[];
  lastUpdate?: string;
}

export default function AnimeDetailPage({ params }: { params: Promise<Params> }) {
  const { pluginId, mediaId } = use(params);
  const router = useRouter();
  const pageRef = useRef<HTMLDivElement>(null);
  const viewRecordedRef = useRef<string | null>(null);
  const prefetchTimersRef = useRef<Record<string, NodeJS.Timeout>>({});
  const [detail, setDetail] = useState<MediaDetail | null>(null);
  const [chapters, setChapters] = useState<Chapter[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [providesVideo, setProvidesVideo] = useState(true);
  const [crossSourceResults, setCrossSourceResults] = useState<Record<string, Array<{ id: string; title: string; cover: string; pluginId: string; pluginName: string }>>>({});
  const [crossSourceLoading, setCrossSourceLoading] = useState(false);
  const [crossSourceError, setCrossSourceError] = useState('');
  const lines = useMemo(() => groupChapterLines(chapters), [chapters]);
  const resumeChapterId = useSyncStore((state) => state.trackingList.find((log) => log.mediaType === 'anime'
    && log.pluginId === pluginId && log.mediaId === mediaId)?.chapterId);

  useEffect(() => {
    let cancelled = false;
    const fetchData = async () => {
      setLoading(true);
      setError('');
      try {
        // Fetch detailed media metadata first
        const detailRes = await fetch(`${API_BASE}/api/plugins/${pluginId}/detail/${mediaId}`);
        const detailData = await detailRes.json();

        if (detailData.error) {
          throw new Error(detailData.error);
        }
        setDetail(detailData.detail);
        cacheMediaInfo({ mediaType: 'anime', pluginId, mediaId }, { title: detailData.detail.title, cover: detailData.detail.cover });

        // Check if this plugin provides video playback
        const pluginsRes = await fetch(`${API_BASE}/api/plugins`);
        const pluginsData = await pluginsRes.json();
        const currentPlugin = pluginsData.plugins?.find((p: any) => p.id === pluginId);
        if (currentPlugin && currentPlugin.providesVideo === false) {
          setProvidesVideo(false);
        }
        
        // Auto-search all video sources in the background so the chapter list is never held up by slow sources
        const loadCrossSources = async () => {
          const searchTitle = cleanTitle(detailData.detail.title);
          setCrossSourceLoading(true);
          try {
            const searchRes = await fetch(`${API_BASE}/api/aggregate/search?q=${encodeURIComponent(searchTitle)}&type=anime`);
            const searchData = await searchRes.json();

            const normTarget = searchTitle.replace(/[\s\-:：·]/g, '').toLowerCase();
            const hubGroup = searchData.items?.find((item: any) =>
              item.title.replace(/[\s\-:：·]/g, '').toLowerCase() === normTarget
            ) || searchData.items?.[0];
            const grouped: Record<string, Array<any>> = {};

            if (hubGroup && hubGroup.sources) {
              const videoSources = hubGroup.sources.filter((s: any) => s.providesVideo);
              for (const source of videoSources) {
                if (!grouped[source.pluginName]) grouped[source.pluginName] = [];
                grouped[source.pluginName].push({
                  id: source.mediaId,
                  title: hubGroup.title,
                  cover: hubGroup.cover,
                  pluginId: source.pluginId,
                  pluginName: source.pluginName
                });
              }
            }
            if (cancelled) return;
            setCrossSourceResults(grouped);
            setCrossSourceLoading(false);

            const probes = Object.entries(grouped).flatMap(([name, items]) => items.map(item => ({ name, item })));
            await Promise.all(probes.map(async ({ name, item }) => {
              try {
                const response = await fetch(`${API_BASE}/api/plugins/${item.pluginId}/chapters/${item.id}`);
                const data = await response.json();
                if (data.error || !Array.isArray(data.chapters) || data.chapters.length > 0 || cancelled) return;
                setCrossSourceResults(current => {
                  const remaining = (current[name] || []).filter(entry => !(entry.pluginId === item.pluginId && entry.id === item.id));
                  const next = { ...current };
                  if (remaining.length) next[name] = remaining; else delete next[name];
                  return next;
                });
              } catch {
                return;
              }
            }));
          } catch (e: any) {
            if (!cancelled) setCrossSourceError('跨源搜索失败，请手动搜索');
          } finally {
            if (!cancelled) setCrossSourceLoading(false);
          }
        };
        void loadCrossSources();

        if (viewRecordedRef.current !== mediaId) {
          viewRecordedRef.current = mediaId;
          recordMediaView({
            mediaType: 'anime',
            mediaId,
            pluginId,
            title: detailData.detail.title,
            cover: detailData.detail.cover,
          });
        }

        // Fetch chapters list
        const chaptersRes = await fetch(`${API_BASE}/api/plugins/${pluginId}/chapters/${mediaId}`);
        const chaptersData = await chaptersRes.json();

        if (chaptersData.error) {
          throw new Error(chaptersData.error);
        }
        setChapters(chaptersData.chapters || []);
      } catch (err: any) {
        setError(err.message || '获取数据失败，请检查后端运行状态。');
      } finally {
        setLoading(false);
      }
    };

    fetchData();
    return () => {
      cancelled = true;
    };
  }, [pluginId, mediaId]);

  // GSAP Entrance Animations
  useEffect(() => {
    const timers = prefetchTimersRef.current;
    if (!loading && detail) {
      const ctx = animateDetailPageEntrance(pageRef.current);
      return () => {
        if (ctx) ctx.revert();
        // Clear all pending prefetch timers on unmount
        Object.values(timers).forEach(clearTimeout);
      };
    }
  }, [loading, detail]);

  const handleBack = (e: React.MouseEvent) => {
    e.preventDefault();
    animateDetailPageExitBack(pageRef.current, () => {
      router.push('/');
    });
  };

  const handleChapterClick = (chapter: Chapter) => {
    const chapterId = chapter.id;
    const query = lineQuery(chapter);
    if (prefetchTimersRef.current[chapterId]) {
      clearTimeout(prefetchTimersRef.current[chapterId]);
    }
    animateDetailPageExitPlay(pageRef.current, () => {
      router.push(`/anime/${pluginId}/${mediaId}/play/${chapterId}${query ? `?${query}` : ''}`);
    });
  };

  const handleChapterMouseEnter = (chapterId: string) => {
    if (prefetchTimersRef.current[chapterId]) return;
    prefetchTimersRef.current[chapterId] = setTimeout(() => {
      playbackCache.prefetch(pluginId, mediaId, chapterId, 'anime');
      delete prefetchTimersRef.current[chapterId];
    }, 150);
  };

  const handleChapterMouseLeave = (chapterId: string) => {
    if (prefetchTimersRef.current[chapterId]) {
      clearTimeout(prefetchTimersRef.current[chapterId]);
      delete prefetchTimersRef.current[chapterId];
    }
  };

  if (loading) {
    return (
      <div className="min-h-screen bg-background flex flex-col items-center justify-center text-textPrimary">
        <Loader2 className="h-10 w-10 text-violet-400 animate-spin mb-4" />
        <p className="text-sm text-textSecondary">正在与沙箱引擎通信并加载 ACG 详情...</p>
      </div>
    );
  }

  if (error || !detail) {
    return (
      <div className="min-h-screen bg-background flex flex-col items-center justify-center px-6 text-textPrimary">
        <div className="max-w-md p-6 rounded-2xl border border-rose-500/20 bg-rose-500/5 text-center">
          <HelpCircle className="h-12 w-12 text-rose-500 mx-auto mb-4" />
          <h2 className="text-lg font-bold text-rose-400 mb-2">获取详情失败</h2>
          <p className="text-sm text-textSecondary mb-6">
            {error || '找不到插件源内容，请确保服务器正在运行并已安装对应插件。'}
          </p>
          <Link
            href="/"
            className="inline-flex items-center text-xs font-semibold px-4 py-2 rounded-xl bg-surface border border-borderSubtle text-textPrimary hover:bg-surfaceLight transition"
          >
            返回首页
          </Link>
        </div>
      </div>
    );
  }

  return (
    <div
      ref={pageRef}
      className="min-h-screen bg-background text-textPrimary relative overflow-hidden pb-24"
    >
      {/* Background Decorative glow */}
      <div className="absolute top-0 left-1/2 -translate-x-1/2 h-[35rem] w-[50rem] rounded-full bg-violet-900/10 blur-[150px] pointer-events-none" />

      <div className="max-w-5xl mx-auto px-6 pt-12 relative z-10">
        {/* Back Button */}
        <Link
          href="/"
          onClick={handleBack}
          className="inline-flex items-center space-x-2 text-textSecondary hover:text-textPrimary transition mb-10 group"
        >
          <ArrowLeft className="h-4 w-4 group-hover:-translate-x-1 transition-transform" />
          <span className="text-sm font-medium">返回发现</span>
        </Link>

        {/* Media Block */}
        <div className="grid grid-cols-1 md:grid-cols-3 gap-12 mb-16">
          {/* Left Column: Cover */}
          <div className="animate-scale-in flex justify-center md:justify-start">
            <div className="w-64 h-88 rounded-2xl overflow-hidden border border-borderSubtle/80 bg-surface relative shadow-2xl group">
              <SmartImage
                src={detail.cover}
                alt={detail.title}
                width={256}
                height={352}
                className="w-full h-full object-cover group-hover:scale-105 transition duration-750"
              />
              <div className="absolute top-4 left-4 px-3 py-1 rounded-full text-[10px] font-bold bg-surface/90 border border-violet-500/30 text-violet-400 backdrop-blur-md">
                {detail.status || '连载中'}
              </div>
            </div>
          </div>

          {/* Right Column: Meta */}
          <div className="md:col-span-2 flex flex-col justify-between">
            <div>
              <h1 className="animate-fade-in text-3xl sm:text-4xl font-extrabold tracking-tight mb-4 bg-gradient-to-r from-white via-textPrimary to-textSecondary bg-clip-text text-transparent">
                {detail.title}
              </h1>
              <FavoriteButton mediaType="anime" pluginId={pluginId} mediaId={mediaId} />

              {/* Badges */}
              <div className="animate-fade-in flex flex-wrap gap-2 mb-6">
                {detail.genres?.map((genre) => (
                  <span
                    key={genre}
                    className="text-xs px-3 py-1 rounded-lg bg-surface border border-borderSubtle text-textSecondary"
                  >
                    {genre}
                  </span>
                ))}
              </div>

              {/* Meta Grid */}
              <div className="animate-fade-in grid grid-cols-2 gap-4 border-y border-borderSubtle py-4 mb-6 text-sm text-textSecondary">
                <div className="flex items-center space-x-2">
                  <User className="h-4 w-4 text-violet-400" />
                  <span>
                    作者: <strong className="text-textPrimary">{detail.author || '未知'}</strong>
                  </span>
                </div>
                <div className="flex items-center space-x-2">
                  <Calendar className="h-4 w-4 text-cyan-400" />
                  <span>
                    更新: <strong className="text-textPrimary">{detail.lastUpdate || '最近'}</strong>
                  </span>
                </div>
              </div>

              {/* Description Box */}
              <div className="animate-fade-in bg-surface/40 border border-borderSubtle rounded-2xl p-5 backdrop-blur-sm">
                <h3 className="text-sm font-semibold text-textSecondary mb-2">作品简介</h3>
                <p className="text-sm text-textSecondary leading-relaxed">
                  {detail.description || '暂无作品简介。该内容由沙箱解析插件动态从数据源抓取。'}
                </p>
              </div>
            </div>

            {/* Plugin badge info */}
            <div className="animate-fade-in flex items-center space-x-2 text-xs text-textTertiary mt-6 md:mt-0">
              <Compass className="h-4 w-4 text-violet-500" />
              <span>
                数据源插件: <strong className="text-textSecondary">{pluginId}</strong>
              </span>
            </div>
          </div>
        </div>

        {/* Chapters Section */}
        <section className="bg-surface/20 border border-borderSubtle/60 rounded-2xl p-6 backdrop-blur-sm">
          <div className="flex items-center space-x-2 border-b border-borderSubtle pb-4 mb-6">
            <Play className="h-5 w-5 text-violet-400" />
            <h2 className="text-lg font-bold text-textPrimary">
              选集 / 章节播放
            </h2>
          </div>

          {providesVideo ? (
            chapters.length > 0 ? (
              <EpisodeSelector
                lines={lines}
                activeChapterId={resumeChapterId}
                listClassName="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-4"
                renderEpisode={(ch, active) => {
                  const episode = episodeNumber(ch);
                  return (
                    <button
                      key={ch.id}
                      onClick={() => handleChapterClick(ch)}
                      onMouseEnter={() => handleChapterMouseEnter(ch.id)}
                      onMouseLeave={() => handleChapterMouseLeave(ch.id)}
                      className={`animate-chapter-btn group relative overflow-hidden text-left bg-surface hover:bg-violet-950/20 border hover:border-violet-500/40 rounded-xl p-4 cursor-pointer transition-all duration-300 active:scale-95 ${active ? 'border-violet-500/60' : 'border-borderSubtle/80'}`}
                    >
                      <div className="flex justify-between items-start">
                        <span className="text-sm font-semibold text-textSecondary group-hover:text-violet-400 transition-colors line-clamp-1 pr-2">
                          {episodeLabel(ch)}
                        </span>
                        <Play className="h-3 w-3 text-textTertiary opacity-0 group-hover:opacity-100 group-hover:text-violet-400 transform translate-x-1 group-hover:translate-x-0 transition-all duration-300 flex-shrink-0 mt-0.5" />
                      </div>
                      {episode !== undefined && (
                        <span className="inline-block mt-2 text-[11px] font-bold px-2 py-0.5 rounded-md bg-violet-500/15 text-violet-300 border border-violet-500/20">
                          第 {episode} 话
                        </span>
                      )}
                    </button>
                  );
                }}
              />
            ) : (
              <div className="text-center py-12 text-textTertiary text-sm">
                该插件源未解析出任何章节内容。
              </div>
            )
          ) : (
            /* Info-only source: Kazumi-style cross-source watch panel */
            <div>
              {chapters.length > 0 && (
                <details className="mb-6 group">
                  <summary className="cursor-pointer text-sm text-textTertiary hover:text-textSecondary transition select-none flex items-center gap-2">
                    <ChevronRight className="h-4 w-4 group-open:rotate-90 transition" />
                    <span>查看章节数据</span>
                  </summary>
                  <div className="mt-4">
                    <EpisodeSelector
                      lines={lines}
                      activeChapterId={resumeChapterId}
                      listClassName="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-4"
                      renderEpisode={(ch) => {
                        const episode = episodeNumber(ch);
                        return (
                          <div
                            key={ch.id}
                            className="text-left bg-surface/60 border border-borderSubtle/50 rounded-xl p-4 opacity-50"
                          >
                            <span className="text-sm font-medium text-textSecondary line-clamp-1">
                              {episodeLabel(ch)}
                            </span>
                            {episode !== undefined && (
                              <span className="inline-block mt-2 text-[11px] font-bold px-2 py-0.5 rounded-md bg-surfaceLight/30 text-textTertiary border border-border/20">
                                第 {episode} 话
                              </span>
                            )}
                          </div>
                        );
                      }}
                    />
                  </div>
                </details>
              )}

              {/* Cross-source watch panel */}
              <div className="rounded-xl bg-violet-950/10 border border-violet-500/20 overflow-hidden">
                <div className="flex items-center gap-3 px-5 py-4 border-b border-violet-500/15">
                  <Tv className="h-5 w-5 text-violet-400" />
                  <div>
                    <p className="text-sm font-semibold text-textPrimary">在线观看</p>
                    <p className="text-xs text-textTertiary">
                      来自视频源的搜索结果，点击进入播放
                    </p>
                  </div>
                </div>

                <div className="p-4">
                  {crossSourceLoading ? (
                    <div className="flex items-center justify-center py-8 gap-3">
                      <Loader2 className="h-5 w-5 text-violet-400 animate-spin" />
                      <span className="text-sm text-textSecondary">
                        正在搜索「{detail.title}」...
                      </span>
                    </div>
                  ) : crossSourceError ? (
                    <div className="text-center py-6">
                      <p className="text-sm text-textSecondary mb-4">{crossSourceError}</p>
                      <Link
                        href={`/search?q=${encodeURIComponent(detail.title)}&type=anime`}
                        className="inline-flex items-center gap-2 text-sm font-semibold px-4 py-2 rounded-xl bg-violet-600 hover:bg-violet-500 text-white transition"
                      >
                        <Search className="h-4 w-4" />
                        <span>手动搜索</span>
                      </Link>
                    </div>
                  ) : Object.keys(crossSourceResults).length === 0 ? (
                    <div className="text-center py-6">
                      <p className="text-sm text-textSecondary mb-1">
                        暂无视频源提供「{detail.title}」的播放
                      </p>
                      <p className="text-xs text-textTertiary mb-4">
                        可能番剧标题与源站不匹配，试试手动搜索
                      </p>
                      <Link
                        href={`/search?q=${encodeURIComponent(detail.title)}&type=anime`}
                        className="inline-flex items-center gap-2 text-sm font-semibold px-4 py-2 rounded-xl bg-surfaceLight hover:bg-surfaceLight text-textPrimary transition"
                      >
                        <Search className="h-4 w-4" />
                        <span>手动搜索</span>
                      </Link>
                    </div>
                  ) : (
                    <div className="space-y-4">
                      {Object.entries(crossSourceResults).map(([sourceName, items]) => (
                        <div key={sourceName}>
                          <div className="flex items-center gap-2 mb-2">
                            <span className="inline-block w-2 h-2 rounded-full bg-emerald-400" />
                            <span className="text-xs font-semibold text-textSecondary">{sourceName}</span>
                            <span className="text-xs text-textTertiary">{items.length} 个结果</span>
                          </div>
                          <div className="flex gap-3 overflow-x-auto pb-2">
                            {items.map((item) => (
                              <Link
                                key={`${item.pluginId}-${item.id}`}
                                href={`/anime/${item.pluginId}/${item.id}`}
                                className="flex-shrink-0 w-28 group cursor-pointer"
                              >
                                <div className="w-28 h-40 rounded-lg overflow-hidden border border-borderSubtle/80 bg-surface group-hover:border-violet-500/40 transition">
                                  <SmartImage
                                    src={item.cover}
                                    alt={item.title}
                                    width={112}
                                    height={160}
                                    className="w-full h-full object-cover group-hover:scale-105 transition duration-500"
                                  />
                                </div>
                                <p className="text-xs text-textSecondary group-hover:text-violet-400 mt-1.5 line-clamp-2 transition leading-tight">
                                  {item.title}
                                </p>
                              </Link>
                            ))}
                          </div>
                        </div>
                      ))}
                    </div>
                  )}
                </div>
              </div>
            </div>
          )}
        </section>

        {providesVideo && (crossSourceLoading || Object.values(crossSourceResults).some(items => items.some(item => item.pluginId !== pluginId))) && (
          <section className="bg-surface/20 border border-borderSubtle/60 rounded-2xl p-6 backdrop-blur-sm">
            <div className="flex items-center space-x-2 border-b border-borderSubtle pb-4 mb-4">
              <Tv className="h-5 w-5 text-violet-400" />
              <h2 className="text-lg font-bold text-textPrimary">换源</h2>
              <span className="text-xs text-textTertiary">当前源播不出来时，换一个来源试试</span>
            </div>
            <div className="flex flex-wrap gap-3">
              {Object.values(crossSourceResults).flat().filter(item => item.pluginId !== pluginId).map(item => (
                <Link
                  key={`${item.pluginId}-${item.id}`}
                  href={`/anime/${item.pluginId}/${item.id}`}
                  className="text-xs px-4 py-2.5 rounded-xl border font-semibold bg-surface border-border text-textSecondary hover:text-textPrimary hover:border-violet-500/40 transition-all active:scale-95"
                >
                  {item.pluginName}
                </Link>
              ))}
              {crossSourceLoading && (
                <span className="flex items-center gap-2 text-xs text-textTertiary">
                  <Loader2 className="h-4 w-4 animate-spin" />
                  正在查找其他来源...
                </span>
              )}
            </div>
          </section>
        )}
      </div>
    </div>
  );
}
