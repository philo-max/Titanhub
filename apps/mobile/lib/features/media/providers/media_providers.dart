import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart';

import '../../../core/network/api_client.dart';
import '../../../core/playback/video_resolver.dart';
import '../../../core/playback/webview_page_probe.dart';
import '../../../core/sandbox/local_plugin_runner.dart';
import '../../../core/sources/local_sources.dart';
import '../../../core/sources/media_source.dart';
import '../../../core/storage/app_database.dart';
import '../../tracking/sync_provider.dart';
import '../models/media_models.dart';

final pluginsListProvider = FutureProvider<List<MediaSource>>((ref) async {
  return ref.watch(localSourcesProvider);
});

Future<T> _withSource<T>(
  Ref ref, {
  required String pluginId,
  required MediaCapability capability,
  required Future<T> Function(LocalPluginRunner runner) local,
  required Future<T> Function(dynamic dio) remote,
}) async {
  final source = ref.watch(sourceByIdProvider(pluginId));
  if (source == null) {
    throw SourceUnavailableException('本机未安装来源「$pluginId」，请在来源列表中选择可用来源。');
  }
  if (source.isMock) {
    throw SourceUnavailableException('来源「${source.name}」仅用于沙箱自测，不提供真实内容。');
  }
  if (!source.supports(capability)) {
    throw SourceUnavailableException(
      '来源「${source.name}」不支持${capability.label}，已支持：${source.capabilitySummary}。',
    );
  }

  final runner = ref.watch(localPluginRunnerProvider);
  try {
    return await local(runner);
  } catch (error) {
    if (!ref.read(remoteEnabledProvider)) {
      throw SourceUnavailableException('来源「${source.name}」本机请求失败：$error');
    }
    final dio = ref.read(apiClientProvider);
    return await remote(dio);
  }
}

typedef SearchRequest = ({String query, MediaTypeFilter type});

List<MediaItem> _parseRemoteSearch(dynamic data, Set<String> localIds) {
  final List<dynamic> groups = data is Map ? (data['items'] ?? const []) : const [];
  final items = <MediaItem>[];
  for (final entry in groups) {
    final group = Map<String, dynamic>.from(entry);
    final sources = [
      for (final s in (group['sources'] as List<dynamic>? ?? const []))
        Map<String, dynamic>.from(s),
    ];
    if (sources.isEmpty) continue;
    final source = sources.firstWhere(
      (s) => localIds.contains(s['pluginId']),
      orElse: () => sources.first,
    );
    items.add(MediaItem.fromJson({
      ...group,
      'id': source['mediaId'],
      'pluginId': source['pluginId'],
      'pluginName': source['pluginName'],
    }));
  }
  return items;
}

const Duration _searchSourceTimeout = Duration(seconds: 10);

final searchMediaProvider =
    FutureProvider.autoDispose.family<SearchOutcome, SearchRequest>((ref, request) async {
  final trimmed = request.query.trim();
  if (trimmed.isEmpty) return const SearchOutcome.empty();

  final isTagQuery = trimmed.startsWith('tag:');
  final plainKeyword = isTagQuery ? trimmed.substring(4).trim() : trimmed;
  if (plainKeyword.isEmpty) return const SearchOutcome.empty();

  final filter = request.type;
  var sources = ref.watch(searchSourcesProvider(filter));
  if (isTagQuery && filter == MediaTypeFilter.anime) {
    final bgmOnly = sources.where((s) => s.id == 'bangumi').toList();
    if (bgmOnly.isNotEmpty) sources = bgmOnly;
  }
  final remoteEnabled = ref.watch(remoteEnabledProvider);
  final runner = ref.watch(localPluginRunnerProvider);
  final active = <CancelToken>{};
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    for (final token in active.toList()) {
      token.cancel('搜索已取消');
    }
  });

  Future<T> search<T>(Future<T> Function(CancelToken) start) async {
    if (disposed) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: 'search'),
        reason: '搜索已取消',
      );
    }
    final token = CancelToken();
    active.add(token);
    final done = Completer<T>();
    final timer = Timer(_searchSourceTimeout, () {
      if (!done.isCompleted) {
        done.completeError(const FormatException('搜索超时（10 秒）'));
      }
      if (!token.isCancelled) {
        token.cancel('搜索超时（10 秒）');
      }
    });
    token.whenCancel.then((error) {
      if (!done.isCompleted) {
        done.completeError(error);
      }
    });
    Future<T>.sync(() => start(token)).then(
      (value) {
        if (!done.isCompleted) done.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    );
    try {
      return await done.future;
    } finally {
      timer.cancel();
      active.remove(token);
    }
  }
  final items = <MediaItem>[];
  final failures = <String, String>{};

  if (sources.isEmpty) {
    failures['来源'] = filter == MediaTypeFilter.all
        ? '没有已启用且支持搜索的来源'
        : '「${filter.label}」分类没有已启用且支持搜索的本机来源';
  }

  final outcomes = await Future.wait([
    for (final source in sources)
      () async {
        try {
          final argQuery = (isTagQuery &&
                  (source.id == 'bangumi' || runner.hasVeneraSource(source.id)))
              ? trimmed
              : plainKeyword;
          final raw = await search<dynamic>(
            (token) => runner.search(source.id, argQuery, cancelToken: token),
          );
          if (raw is! List) {
            return (items: const <MediaItem>[], error: null as String?);
          }
          final found = <MediaItem>[];
          for (final entry in raw) {
            final map = Map<String, dynamic>.from(entry);
            map['pluginId'] = source.id;
            map['pluginName'] = source.name;
            found.add(MediaItem.fromJson(map));
          }
          return (items: found, error: null as String?);
        } catch (error) {
          return (items: const <MediaItem>[], error: '$error' as String?);
        }
      }(),
  ]);
  if (disposed) return const SearchOutcome.empty();
  for (var i = 0; i < sources.length; i++) {
    items.addAll(outcomes[i].items);
    final error = outcomes[i].error;
    if (error != null) failures[sources[i].name] = error;
  }

  if (remoteEnabled && items.isEmpty) {
    try {
      final dio = ref.read(apiClientProvider);
      final localIds = {for (final s in ref.read(localSourcesProvider)) s.id};
      final response = await search((token) => dio.get(
        '/api/aggregate/search',
        cancelToken: token,
        queryParameters: {
          'q': trimmed,
          if (filter.type != null) 'type': filter.type,
        },
      ));
      items.addAll(_parseRemoteSearch(response.data, localIds));
    } catch (error) {
      if (disposed) return const SearchOutcome.empty();
      failures['服务器'] = '$error';
    }
  }

  return SearchOutcome(
    items: items,
    failures: failures,
    searchedSources: sources.length,
    remoteRequested: remoteEnabled,
  );
});

final mediaDetailProvider =
    FutureProvider.family<MediaDetail, ({String pluginId, String mediaId})>((ref, arg) async {
  return _withSource<MediaDetail>(
    ref,
    pluginId: arg.pluginId,
    capability: MediaCapability.detail,
    local: (runner) async {
      final data = await runner.call(arg.pluginId, 'getDetail', [arg.mediaId]);
      return MediaDetail.fromJson(Map<String, dynamic>.from(data));
    },
    remote: (dio) async {
      final response = await dio.get('/api/plugins/${arg.pluginId}/detail/${arg.mediaId}');
      return MediaDetail.fromJson(Map<String, dynamic>.from(response.data['detail']));
    },
  );
});

final mediaChaptersProvider =
    FutureProvider.family<List<Chapter>, ({String pluginId, String mediaId})>((ref, arg) async {
  return _withSource<List<Chapter>>(
    ref,
    pluginId: arg.pluginId,
    capability: MediaCapability.chapters,
    local: (runner) async {
      final List<dynamic> raw = await runner.call(arg.pluginId, 'getChapters', [arg.mediaId]);
      return raw.map((c) => Chapter.fromJson(Map<String, dynamic>.from(c))).toList();
    },
    remote: (dio) async {
      final response = await dio.get('/api/plugins/${arg.pluginId}/chapters/${arg.mediaId}');
      final List<dynamic> raw = response.data['chapters'] ?? [];
      return raw.map((c) => Chapter.fromJson(Map<String, dynamic>.from(c))).toList();
    },
  );
});

final mediaVideoSourcesProvider =
    FutureProvider.autoDispose.family<List<VideoSource>, ({String pluginId, String chapterId})>((ref, arg) async {
  final session = VideoResolveSession(ref.watch(videoResolverProvider));
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    session.cancel();
  });
  final sources = await _withSource<List<VideoSource>>(
    ref,
    pluginId: arg.pluginId,
    capability: MediaCapability.video,
    local: (runner) async {
      final List<dynamic> raw = await runner.call(arg.pluginId, 'getVideoUrl', [arg.chapterId]);
      return raw.map((v) => VideoSource.fromJson(Map<String, dynamic>.from(v))).toList();
    },
    remote: (dio) async {
      final response = await dio.get('/api/plugins/${arg.pluginId}/video/${arg.chapterId}');
      final List<dynamic> raw = response.data['videos'] ?? [];
      return raw.map((v) => VideoSource.fromJson(Map<String, dynamic>.from(v))).toList();
    },
  );
  if (disposed) {
    throw const VideoResolveException(VideoResolveFailure.cancelled, '播放请求已取消');
  }
  final playable = <VideoSource>[];
  for (final source in sources) {
    playable.add(await session.resolve(source));
  }
  return playable;
});

final videoResolverProvider = Provider<VideoResolver>((ref) {
  return VideoResolver(probeFactory: createWebViewPageProbe);
});

final mediaDanmakusProvider =
    FutureProvider.family<List<DanmakuComment>, ({String pluginId, String mediaId, String chapterId})>(
        (ref, arg) async {
  if (!ref.watch(remoteEnabledProvider)) return const <DanmakuComment>[];
  try {
    final dio = ref.read(apiClientProvider);
    final response = await dio.get('/api/danmaku/${arg.pluginId}/${arg.mediaId}/${arg.chapterId}');
    final List<dynamic> raw = response.data['comments'] ?? [];
    return raw.map((c) => DanmakuComment.fromJson(Map<String, dynamic>.from(c))).toList();
  } catch (_) {
    return const <DanmakuComment>[];
  }
});

final mangaPagesProvider =
    FutureProvider.family<List<String>, ({String pluginId, String chapterId})>((ref, arg) async {
  final dataSaver = ref.watch(dataSaverEnabledProvider);
  return _withSource<List<String>>(
    ref,
    pluginId: arg.pluginId,
    capability: MediaCapability.images,
    local: (runner) async {
      final callArgs = arg.pluginId == 'mangadex' && dataSaver
          ? <dynamic>[arg.chapterId, {'dataSaver': true}]
          : <dynamic>[arg.chapterId];
      final List<dynamic> raw = await runner.call(arg.pluginId, 'getImages', callArgs);
      return List<String>.from(raw);
    },
    remote: (dio) async {
      final response = await dio.get('/api/plugins/${arg.pluginId}/images/${arg.chapterId}');
      return List<String>.from(response.data['images'] ?? const []);
    },
  );
});

final sourceExploreTabsProvider = FutureProvider.family<List<String>, String>((ref, pluginId) async {
  final runner = ref.watch(localPluginRunnerProvider);
  return runner.exploreTabsFor(pluginId);
});

typedef ExploreRequest = ({String pluginId, String tab, String mediaType});
typedef PagedExploreRequest = ({String pluginId, String tab, String mediaType, int page});

Future<List<MediaItem>> _fetchExploreItems(
  Ref ref, {
  required String pluginId,
  required String tab,
  required String mediaType,
  required int page,
}) async {
  final runner = ref.watch(localPluginRunnerProvider);
  final source = ref.watch(sourceByIdProvider(pluginId));
  final isVenera = runner.hasVeneraSource(pluginId);
  final callArg = (isVenera ||
          (pluginId == 'bangumi' && tab.isNotEmpty) ||
          (pluginId == 'mangadex' && tab.isNotEmpty))
      ? tab
      : mediaType;
  final args = (page > 1 && !isVenera) ? <dynamic>[callArg, page] : <dynamic>[callArg];
  final raw = await runner
      .call(pluginId, 'explore', args)
      .timeout(_searchSourceTimeout);
  if (raw is! List) return const <MediaItem>[];
  final items = [
    for (final entry in raw)
      if (entry is Map)
        MediaItem.fromJson({
          ...Map<String, dynamic>.from(entry),
          'pluginId': pluginId,
          'pluginName': source?.name ?? pluginId,
        }),
  ];
  // 对仅支持单页返回的 Venera 发现源，在「换一批」(page > 1) 时按确定性偏移轮换，避免每次看到固定前几本。
  if (isVenera && page > 1 && items.length > 6) {
    final shift = ((page - 1) * 9) % items.length;
    return [...items.sublist(shift), ...items.sublist(0, shift)];
  }
  return items;
}

final sourceExploreItemsProvider = FutureProvider.family<List<MediaItem>, ExploreRequest>((ref, arg) {
  return _fetchExploreItems(
    ref,
    pluginId: arg.pluginId,
    tab: arg.tab,
    mediaType: arg.mediaType,
    page: 1,
  );
});

final sourceExplorePagedProvider =
    FutureProvider.family<List<MediaItem>, PagedExploreRequest>((ref, arg) {
  return _fetchExploreItems(
    ref,
    pluginId: arg.pluginId,
    tab: arg.tab,
    mediaType: arg.mediaType,
    page: arg.page < 1 ? 1 : arg.page,
  );
});

final recentTrackingProvider =
    FutureProvider.autoDispose.family<List<LocalTrackingData>, String?>((ref, mediaType) async {
  final db = ref.watch(databaseProvider);
  try {
    return await db.getRecentTracking(limit: 8, mediaType: mediaType);
  } catch (_) {
    return const <LocalTrackingData>[];
  }
});

/// Automatically probes enabled playable/readable sources in the background for
/// a metadata-only [title] (e.g. from Bangumi rankings) and returns the best
/// working matches so the user can jump straight to playback/reading in 1 tap.
final autoMatchedSourcesProvider = FutureProvider.autoDispose
    .family<List<MediaItem>, String>((ref, title) async {
  final query = title.trim();
  if (query.isEmpty) return const <MediaItem>[];
  final runner = ref.watch(localPluginRunnerProvider);
  final active = ref.watch(activeSourcesProvider);
  final candidates = [
    for (final s in active)
      if (s.supports(MediaCapability.video) || s.supports(MediaCapability.content))
        s,
  ].take(8).toList();
  if (candidates.isEmpty) return const <MediaItem>[];

  final activeTokens = <CancelToken>{};
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    for (final token in activeTokens.toList()) {
      token.cancel('搜索已取消');
    }
  });

  final lower = query.toLowerCase();
  final perSource = await Future.wait<MediaItem?>([
    for (final source in candidates)
      () async {
        if (disposed) return null;
        final token = CancelToken();
        activeTokens.add(token);
        final done = Completer<dynamic>();
        final timer = Timer(const Duration(seconds: 6), () {
          if (!done.isCompleted) {
            done.completeError(TimeoutException('搜索超时（6 秒）'));
          }
          if (!token.isCancelled) {
            token.cancel('搜索超时（6 秒）');
          }
        });
        token.whenCancel.then((error) {
          if (!done.isCompleted) done.completeError(error);
        });
        Future<dynamic>.sync(() => runner.search(source.id, query, cancelToken: token)).then(
          (value) {
            if (!done.isCompleted) done.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            if (!done.isCompleted) done.completeError(error, stack);
          },
        );
        try {
          final raw = await done.future;
          if (disposed || raw is! List || raw.isEmpty) return null;
          Map<String, dynamic>? best;
          for (final entry in raw) {
            if (entry is! Map) continue;
            final map = Map<String, dynamic>.from(entry);
            final t = '${map['title'] ?? ''}'.toLowerCase();
            if (t == lower || t.contains(lower) || lower.contains(t)) {
              best = map;
              break;
            }
            best ??= map;
          }
          if (best == null) return null;
          return MediaItem.fromJson({
            ...best,
            'pluginId': source.id,
            'pluginName': source.name,
          });
        } catch (_) {
          return null;
        } finally {
          timer.cancel();
          activeTokens.remove(token);
        }
      }(),
  ]);
  return perSource.whereType<MediaItem>().toList();
});

final novelContentProvider =
    FutureProvider.family<String, ({String pluginId, String chapterId})>((ref, arg) async {
  return _withSource<String>(
    ref,
    pluginId: arg.pluginId,
    capability: MediaCapability.content,
    local: (runner) async {
      final content = await runner.call(arg.pluginId, 'getContent', [arg.chapterId]);
      return content?.toString() ?? '';
    },
    remote: (dio) async {
      final response = await dio.get('/api/plugins/${arg.pluginId}/content/${arg.chapterId}');
      return (response.data['content'] ?? '').toString();
    },
  );
});

final isFavoriteProvider =
    StreamProvider.family<bool, ({String pluginId, String mediaId})>((ref, arg) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.localFavorites)
        ..where((t) => t.mediaId.equals(arg.mediaId) & t.pluginId.equals(arg.pluginId)))
      .watch()
      .map((list) => list.isNotEmpty);
});

final lastTrackingProvider =
    StreamProvider.family<LocalTrackingData?, ({String pluginId, String mediaId})>((ref, arg) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.localTracking)
        ..where((t) => t.mediaId.equals(arg.mediaId) & t.pluginId.equals(arg.pluginId)))
      .watchSingleOrNull();
});
