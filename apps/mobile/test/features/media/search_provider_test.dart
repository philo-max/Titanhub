import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:titanhub/core/network/api_client.dart';
import 'package:titanhub/core/sandbox/js_engine.dart';
import 'package:titanhub/core/sandbox/local_plugin_runner.dart';
import 'package:titanhub/core/sandbox/search_invocation.dart';
import 'package:titanhub/core/sources/kazumi/kazumi_rule.dart';
import 'package:titanhub/core/sources/kazumi/kazumi_source.dart';
import 'package:titanhub/core/sources/local_sources.dart';
import 'package:titanhub/core/sources/media_source.dart';
import 'package:titanhub/core/sources/novel/legado_book_source.dart';
import 'package:titanhub/core/sources/novel/linovelib_source.dart';
import 'package:titanhub/core/sources/seven_se_fun_source.dart';
import 'package:titanhub/core/sources/venera/venera_source.dart';
import 'package:titanhub/core/sources/venera/venera_store.dart';
import 'package:titanhub/features/media/providers/media_providers.dart';
import 'package:titanhub/features/search/views/search_screen.dart';

import '../../core/sources/venera/venera_test_support.dart';

const _sources = [
  MediaSource(id: 'anime-a', name: '动漫A', types: ['anime'],
      capabilities: {MediaCapability.search}),
  MediaSource(id: 'manga-a', name: '漫画A', types: ['manga'],
      capabilities: {MediaCapability.search}),
];

class _RecordingRunner extends LocalPluginRunner {
  final calls = <String>[];
  final gates = <String, Completer<void>>{};
  final failing = <String>{};

  @override
  Future<dynamic> call(String pluginId, String method, List<dynamic> args) async {
    calls.add(pluginId);
    await gates[pluginId]?.future;
    if (failing.contains(pluginId)) throw StateError('$pluginId 网络不可用');
    return [
      {'id': '$pluginId-1', 'title': '${args.first}@$pluginId', 'cover': ''},
    ];
  }
}

class _FakeServer {
  final requests = <RequestOptions>[];
  Object? error;

  Dio dio() {
    final dio = Dio();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options);
      if (error != null) {
        handler.reject(DioException(requestOptions: options, error: error));
        return;
      }
      handler.resolve(Response(requestOptions: options, statusCode: 200, data: {
        'items': [
          {
            'id': 'group',
            'title': '远端结果',
            'cover': 'https://img.test/c.jpg',
            'mediaType': options.queryParameters['type'] ?? 'anime',
            'sources': [
              {'pluginId': 'server-only', 'pluginName': '服务器来源', 'mediaId': 'r-1'},
              {'pluginId': 'manga-a', 'pluginName': '漫画A', 'mediaId': 'r-2'},
            ],
          },
        ],
      }));
    }));
    return dio;
  }
}

class _BlockingSearchAdapter implements HttpClientAdapter {
  _BlockingSearchAdapter({this.newResponse = '{"items":[{"id":"new","name":"new"}]}'});

  final String newResponse;
  final started = Completer<void>();
  final cancelled = Completer<void>();
  int requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    if (options.uri.queryParameters['q'] == 'new') {
      return ResponseBody.fromString(
        newResponse,
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (!started.isCompleted) started.complete();
    await (cancelFuture ?? cancelled.future);
    if (!cancelled.isCompleted) cancelled.complete();
    return ResponseBody.fromString('{"items":[]}', 200);
  }

  @override
  void close({bool force = false}) {
    if (!cancelled.isCompleted) cancelled.complete();
  }
}

class _VeneraRunner extends LocalPluginRunner {
  _VeneraRunner(this.invoke);
  final Future<dynamic> Function(String, List<dynamic>) invoke;

  @override
  Future<dynamic> call(String pluginId, String method, List<dynamic> args) =>
      invoke(method, args);
}

ProviderContainer _container(_RecordingRunner runner, {_FakeServer? server, Dio? dio}) {
  return ProviderContainer(overrides: [
    localSourcesProvider.overrideWithValue(_sources),
    enabledSourceIdsProvider.overrideWith((ref) => {for (final s in _sources) s.id}),
    localPluginRunnerProvider.overrideWithValue(runner),
    if (server != null) apiClientProvider.overrideWithValue(server.dio()),
    if (dio != null) apiClientProvider.overrideWithValue(dio),
  ]);
}

void main() {
  test('replacing an active Venera search aborts its HTTP and preserves the next invocation', () async {
    final dir = Directory.systemTemp.createTempSync('search-cancel');
    final adapter = _BlockingSearchAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final source = VeneraSource(fixtureMeta(), fixtureSourceCode(),
        store: VeneraStore(dir), dio: dio);
    final container = ProviderContainer(overrides: [
      localSourcesProvider.overrideWithValue([_sources[1]]),
      enabledSourceIdsProvider.overrideWith((ref) => {'manga-a'}),
      localPluginRunnerProvider.overrideWithValue(_VeneraRunner(source.call)),
    ]);
    addTearDown(() {
      container.dispose();
      source.dispose();
      dio.close(force: true);
      dir.deleteSync(recursive: true);
    });
    final old = container.listen(
      searchMediaProvider((query: 'old', type: MediaTypeFilter.manga)),
      (_, __) {},
    );
    await adapter.started.future.timeout(const Duration(seconds: 2));
    final nextProvider = searchMediaProvider((query: 'new', type: MediaTypeFilter.manga));
    final next = container.listen(nextProvider, (_, __) {});
    addTearDown(next.close);
    old.close();
    await container.pump();
    await adapter.cancelled.future.timeout(const Duration(seconds: 2));
    expect(adapter.cancelled.isCompleted, isTrue);
    final nextOutcome = await container.read(nextProvider.future).timeout(const Duration(seconds: 2));
    expect(nextOutcome.items.single.id, 'new');
  }, skip: !quickJsAvailable());

  testWidgets('a 10-second deadline aborts the native source transport', (tester) async {
    final adapter = _BlockingSearchAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final source = SevenSeFunSource(dio: dio);
    final container = ProviderContainer(overrides: [
      localSourcesProvider.overrideWithValue([_sources[0]]),
      enabledSourceIdsProvider.overrideWith((ref) => {'anime-a'}),
      localPluginRunnerProvider.overrideWithValue(_VeneraRunner(source.call)),
    ]);
    addTearDown(() { container.dispose(); dio.close(force: true); });
    final provider = searchMediaProvider((query: 'old', type: MediaTypeFilter.anime));
    final subscription = container.listen(provider, (_, __) {});
    addTearDown(subscription.close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.started.isCompleted, isTrue);
    await tester.pump(const Duration(milliseconds: 9998));
    expect(adapter.cancelled.isCompleted, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.cancelled.isCompleted, isTrue);
    expect(container.read(provider).requireValue.failures['动漫A'], contains('10 秒'));
  });

  testWidgets('pushing another page cancels the covered search', (tester) async {
    final adapter = _BlockingSearchAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final container = _container(_RecordingRunner(), dio: dio);
    addTearDown(() { container.dispose(); dio.close(force: true); });
    container.read(remoteEnabledProvider.notifier).state = true;
    container.read(selectedMediaTypeProvider.notifier).state = MediaTypeFilter.movie;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(navigatorKey: navigator, home: const SearchScreen(initialQuery: 'old')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.started.isCompleted, isTrue);
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(adapter.cancelled.isCompleted, isTrue);
  });

  testWidgets('changing query in SearchScreen aborts the previous underlying request', (tester) async {
    final adapter = _BlockingSearchAdapter(
      newResponse: '{"items":[{"id":"g1","title":"新结果","cover":"","mediaType":"movie","sources":[{"pluginId":"server-only","pluginName":"服务器","mediaId":"new-1"}]}]}',
    );
    final dio = Dio()..httpClientAdapter = adapter;
    final container = _container(_RecordingRunner(), dio: dio);
    addTearDown(() { container.dispose(); dio.close(force: true); });
    container.read(remoteEnabledProvider.notifier).state = true;
    container.read(selectedMediaTypeProvider.notifier).state = MediaTypeFilter.movie;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: SearchScreen(initialQuery: 'old')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.started.isCompleted, isTrue);
    await tester.enterText(find.byType(TextField), 'new');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.cancelled.isCompleted, isTrue);
    expect(find.text('新结果'), findsOneWidget);
  });

  testWidgets('a 10-second deadline aborts remote aggregate search transport', (tester) async {
    final adapter = _BlockingSearchAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final container = _container(_RecordingRunner(), dio: dio);
    addTearDown(() { container.dispose(); dio.close(force: true); });
    container.read(remoteEnabledProvider.notifier).state = true;
    final provider = searchMediaProvider((query: 'old', type: MediaTypeFilter.movie));
    final subscription = container.listen(provider, (_, __) {});
    addTearDown(subscription.close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.started.isCompleted, isTrue);
    await tester.pump(const Duration(milliseconds: 9998));
    expect(adapter.cancelled.isCompleted, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(adapter.cancelled.isCompleted, isTrue);
    expect(container.read(provider).requireValue.failures['服务器'], contains('10 秒'));
  });

  test('search cancellation propagates to Kazumi, Linovelib, Legado, and JsEngine transports', () async {
    // Kazumi
    {
      final adapter = _BlockingSearchAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final rule = KazumiRule.fromJson({
        'name': 'fixture',
        'baseURL': 'https://kazumi.test',
        'searchURL': 'https://kazumi.test/search?q=@keyword',
        'searchList': '//div',
        'searchName': '//a',
        'searchResult': '//a/@href',
      });
      final source = KazumiSource(rule, dio: dio);
      addTearDown(() { source.dispose(); dio.close(force: true); });
      final token = CancelToken();
      final future = runSearchInvocation(token, () => source.search('old'));
      await adapter.started.future.timeout(const Duration(seconds: 2));
      token.cancel('test cancel');
      await expectLater(future, throwsA(isA<Object>()));
      expect(adapter.cancelled.isCompleted, isTrue);
    }

    // Linovelib (must not fall back from POST to GET after cancel)
    {
      final adapter = _BlockingSearchAdapter();
      final dio = Dio(BaseOptions(baseUrl: LinovelibSource.baseUrl))..httpClientAdapter = adapter;
      final source = LinovelibSource(dio: dio);
      addTearDown(source.dispose);
      final token = CancelToken();
      final future = runSearchInvocation(token, () => source.search('old'));
      await adapter.started.future.timeout(const Duration(seconds: 2));
      token.cancel('test cancel');
      await expectLater(future, throwsA(isA<Object>()));
      expect(adapter.cancelled.isCompleted, isTrue);
      expect(adapter.requests, 1);
    }

    // Legado
    {
      final adapter = _BlockingSearchAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final source = LegadoBookSource(
        name: 'fixture',
        baseUrl: 'https://legado.test',
        searchUrl: '/search?q={{key}}',
        ruleSearch: const LegadoSearchRule(bookList: '.item', name: 'a@text', bookUrl: 'a@href'),
        ruleToc: const LegadoTocRule(chapterList: '.ch', chapterName: 'a@text', chapterUrl: 'a@href'),
        contentRule: '.content@text',
      );
      final runner = LegadoRuleRunner(source: source, dio: dio);
      addTearDown(() => dio.close(force: true));
      final token = CancelToken();
      final future = runSearchInvocation(token, () => runner.search('old'));
      await adapter.started.future.timeout(const Duration(seconds: 2));
      token.cancel('test cancel');
      await expectLater(future, throwsA(isA<Object>()));
      expect(adapter.cancelled.isCompleted, isTrue);
    }

    // JsEngine (when native QuickJS is available)
    if (quickJsAvailable()) {
      final adapter = _BlockingSearchAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final engine = JsEngine(dio: dio);
      addTearDown(() { engine.dispose(); dio.close(force: true); });
      await engine.loadPlugin('''
        globalThis.plugin = {
          search: async function(q) {
            const r = await fetch('https://jsengine.test/search?q=' + encodeURIComponent(q));
            return await r.json();
          }
        };
      ''');
      final token = CancelToken();
      final future = runSearchInvocation(token, () => engine.callPluginMethod('search', ['old']));
      await adapter.started.future.timeout(const Duration(seconds: 2));
      token.cancel('test cancel');
      await expectLater(future, throwsA(isA<Object>()));
      await adapter.cancelled.future.timeout(const Duration(seconds: 2));
      expect(adapter.cancelled.isCompleted, isTrue);
    }
  });

  test('removing the last listener cancels the underlying remote search', () async {
    final adapter = _BlockingSearchAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final container = _container(_RecordingRunner(), dio: dio);
    addTearDown(container.dispose);
    addTearDown(() => dio.close(force: true));
    container.read(remoteEnabledProvider.notifier).state = true;
    final subscription = container.listen(
      searchMediaProvider((query: 'old', type: MediaTypeFilter.novel)),
      (_, __) {},
    );
    await adapter.started.future.timeout(const Duration(seconds: 1));
    subscription.close();
    await container.pump();
    await adapter.cancelled.future.timeout(const Duration(seconds: 2));
    expect(adapter.cancelled.isCompleted, isTrue);
  });

  test('全部分类搜索全部启用来源', () async {
    final runner = _RecordingRunner();
    final container = _container(runner);
    addTearDown(container.dispose);
    final outcome = await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.all)).future);
    expect(runner.calls, unorderedEquals(['anime-a', 'manga-a']));
    expect(outcome.items.map((i) => i.pluginId), unorderedEquals(['anime-a', 'manga-a']));
    expect(outcome.searchedSources, 2);
  });

  test('选择漫画只请求漫画来源', () async {
    final runner = _RecordingRunner();
    final container = _container(runner);
    addTearDown(container.dispose);
    final outcome = await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.manga)).future);
    expect(runner.calls, ['manga-a']);
    expect(outcome.items.single.pluginId, 'manga-a');
    expect(outcome.items.single.title, '海贼@manga-a');
  });

  test('分类没有来源时明确提示且不请求任何来源', () async {
    final runner = _RecordingRunner();
    final container = _container(runner);
    addTearDown(container.dispose);
    final outcome = await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.novel)).future);
    expect(runner.calls, isEmpty);
    expect(outcome.items, isEmpty);
    expect(outcome.searchedSources, 0);
    expect(outcome.failures.values.single, contains('小说'));
  });

  test('来源失败记录原因而不伪造结果', () async {
    final runner = _RecordingRunner()..failing.add('anime-a');
    final container = _container(runner);
    addTearDown(container.dispose);
    final outcome = await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.anime)).future);
    expect(outcome.items, isEmpty);
    expect(outcome.failures['动漫A'], contains('网络不可用'));
  });

  test('切换分类后旧请求结果不混入新分类', () async {
    final runner = _RecordingRunner()..gates['anime-a'] = Completer<void>();
    final container = _container(runner);
    addTearDown(container.dispose);
    final animeFuture = container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.anime)).future);
    final manga = await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.manga)).future);
    runner.gates['anime-a']!.complete();
    final anime = await animeFuture;
    expect(manga.items.map((i) => i.pluginId), ['manga-a']);
    expect(anime.items.map((i) => i.pluginId), ['anime-a']);
    final mangaAgain = await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.manga)).future);
    expect(mangaAgain.items.map((i) => i.pluginId), ['manga-a']);
  });

  test('远端关闭时不访问服务器', () async {
    final runner = _RecordingRunner();
    final server = _FakeServer();
    final container = _container(runner, server: server);
    addTearDown(container.dispose);
    await container
        .read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.movie)).future);
    expect(server.requests, isEmpty);
  });

  test('本机无结果时远端回退携带分类 type 参数', () async {
    final runner = _RecordingRunner();
    final server = _FakeServer();
    final container = _container(runner, server: server);
    addTearDown(container.dispose);
    container.read(remoteEnabledProvider.notifier).state = true;
    final provider = searchMediaProvider((query: '海贼', type: MediaTypeFilter.movie));
    final sub = container.listen(provider, (_, __) {});
    addTearDown(sub.close);
    final outcome = await container.read(provider.future);
    final request = server.requests.single;
    expect(request.path, '/api/aggregate/search');
    expect(request.queryParameters, {'q': '海贼', 'type': 'movie'});
    expect(outcome.remoteRequested, isTrue);
    expect(outcome.items.single.title, '远端结果');
    expect(outcome.items.single.pluginId, 'manga-a');
    expect(outcome.items.single.id, 'r-2');
  });

  test('全部分类远端回退不传 type', () async {
    final runner = _RecordingRunner()..failing.addAll(['anime-a', 'manga-a']);
    final server = _FakeServer();
    final container = _container(runner, server: server);
    addTearDown(container.dispose);
    container.read(remoteEnabledProvider.notifier).state = true;
    final provider = searchMediaProvider((query: '海贼', type: MediaTypeFilter.all));
    final sub = container.listen(provider, (_, __) {});
    addTearDown(sub.close);
    await container.read(provider.future);
    expect(server.requests.single.queryParameters, {'q': '海贼'});
  });

  test('本机有结果时不触发远端回退', () async {
    final runner = _RecordingRunner();
    final server = _FakeServer();
    final container = _container(runner, server: server);
    addTearDown(container.dispose);
    container.read(remoteEnabledProvider.notifier).state = true;
    await container.read(searchMediaProvider((query: '海贼', type: MediaTypeFilter.manga)).future);
    expect(server.requests, isEmpty);
  });

  test('远端回退失败时记录服务器错误', () async {
    final runner = _RecordingRunner();
    final server = _FakeServer()..error = StateError('连接被拒绝');
    final container = _container(runner, server: server);
    addTearDown(container.dispose);
    container.read(remoteEnabledProvider.notifier).state = true;
    final provider = searchMediaProvider((query: '海贼', type: MediaTypeFilter.novel));
    final sub = container.listen(provider, (_, __) {});
    addTearDown(sub.close);
    final outcome = await container.read(provider.future);
    expect(outcome.items, isEmpty);
    expect(outcome.failures.keys, contains('服务器'));
    expect(outcome.failures.values.first, contains('小说'));
  });

  test('动漫标签搜索(tag:)优先路由到 Bangumi 并跳过仅支持标题搜索的动漫源', () async {
    final runner = _RecordingRunner();
    const tagSources = [
      MediaSource(id: 'bangumi', name: 'Bangumi', types: ['anime'],
          capabilities: {MediaCapability.search}),
      MediaSource(id: 'kazumi-7sefun', name: '7sefun', types: ['anime'],
          capabilities: {MediaCapability.search}),
      MediaSource(id: 'manga-a', name: '漫画A', types: ['manga'],
          capabilities: {MediaCapability.search}),
    ];
    final container = ProviderContainer(overrides: [
      localSourcesProvider.overrideWithValue(tagSources),
      enabledSourceIdsProvider.overrideWith((ref) => {for (final s in tagSources) s.id}),
      localPluginRunnerProvider.overrideWithValue(runner),
    ]);
    addTearDown(container.dispose);

    final outcome = await container
        .read(searchMediaProvider((query: 'tag:校园', type: MediaTypeFilter.anime)).future);
    expect(runner.calls, ['bangumi']);
    expect(outcome.items.single.pluginId, 'bangumi');
    expect(outcome.items.single.title, 'tag:校园@bangumi');
  });
}
