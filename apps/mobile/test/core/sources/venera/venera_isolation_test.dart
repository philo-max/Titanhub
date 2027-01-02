import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:titanhub/core/sources/venera/venera_cookies.dart';
import 'package:titanhub/core/sources/venera/venera_host.dart';
import 'package:titanhub/core/sources/venera/venera_network_policy.dart';
import 'package:titanhub/core/sources/venera/venera_engine.dart';
import 'package:titanhub/core/sources/venera/venera_session.dart';

import 'venera_test_support.dart';

Future<Map> _request(VeneraHost host, Completer<Map> response, String url, {Map<String, String> headers = const {}}) async {
  final initial = jsonDecode(host.handle(jsonEncode({'m': 'http', 'id': 'test', 'p': {'method': 'GET', 'url': url, 'headers': headers}}))) as Map;
  expect(initial['ok'], true);
  return response.future.timeout(const Duration(seconds: 3));
}

void main() {
  test('network grants are exact origins and never permit loopback/link-local', () {
    final p = VeneraNetworkPolicy(allowedOrigin: 'http://192.168.50.10:8080');
    expect(p.checkUrl('http://192.168.50.10:8080/x').host, '192.168.50.10');
    for (final url in ['http://192.168.50.10/', 'http://192.168.50.11:8080/',
      'http://127.0.0.1/', 'http://169.254.169.254/', 'http://[::1]/', 'http://[::ffff:127.0.0.1]/',
      'http://[fe80::1]/', 'http://100.64.0.1/', 'http://localhost./', 'http://user@public.test/']) {
      expect(() => p.checkUrl(url), throwsVenera('请求地址'));
    }
    expect(p.permitsAddress(Uri.parse('https://public.test'), InternetAddress('10.0.0.1')), false);
    expect(p.permitsAddress(Uri.parse('https://public.test'), InternetAddress('8.8.8.8')), true);
    expect(p.permitsAddress(Uri.parse('http://192.168.50.10:8080'), InternetAddress('192.168.50.10')), true);
    p.allowedOrigin = null;
    expect(() => p.checkUrl('http://192.168.50.10:8080/x'), throwsVenera('未经授权'));
  });

  test('redirect to private IP is rejected before second request', () async {
    final adapter = FakeAdapter([route('/start', (_, __) => FakeReply.text('', status: 302, headers: {'location': ['http://10.1.2.3/private']}))]);
    final result = Completer<Map>();
    final host = VeneraHost(settle: (_, json) => result.complete(jsonDecode(json) as Map),
      persist: (_, __) async {}, dio: fakeDio(adapter));
    addTearDown(host.close);
    final response = await _request(host, result, 'https://public.test/start');
    expect(response['ok'], false);
    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.first.followRedirects, false);
  });

  test('cross-origin redirect strips custom keys, authorization and explicit Cookie', () async {
    final adapter = FakeAdapter([
      route('/start', (_, __) => FakeReply.text('', status: 302, headers: {'location': ['https://other.test/end']})),
      route('/end', (_, __) => FakeReply.text('ok')),
    ]);
    final result = Completer<Map>();
    final host = VeneraHost(settle: (_, json) => result.complete(jsonDecode(json) as Map),
      persist: (_, __) async {}, dio: fakeDio(adapter));
    addTearDown(host.close);
    expect((await _request(host, result, 'https://public.test/start', headers: {
      'Authorization': 'Bearer fixture', 'X-Api-Key': 'fixture', 'Cookie': 'fixture=1',
    }))['ok'], true);
    expect(adapter.requests, hasLength(2));
    final names = adapter.requests.last.headers.keys.map((k) => k.toLowerCase());
    expect(names, isNot(contains('authorization')));
    expect(names, isNot(contains('x-api-key')));
    expect(names, isNot(contains('cookie')));
  });

  test('source data bridge cannot write or delete host-managed settings', () {
    final host = VeneraHost(settle: (_, __) {}, persist: (_, __) async {}, data: {'settings': {'domain': 'original'}});
    addTearDown(host.close);
    for (final method in ['save_data', 'delete_data']) {
      final result = jsonDecode(host.handle(jsonEncode({'m': method, 'p': {'key': 'settings', 'data': {}}}))) as Map;
      expect(result['ok'], false);
    }
    expect(host.data['settings'], {'domain': 'original'});
  });

  // Deliberately offline fixture. Worker watchdog must keep the main isolate
  // responsive even when an untrusted source constructor executes forever.
  final requireRunaway = Platform.environment['TITANHUB_REQUIRE_NATIVE_RUNAWAY'] == '1';
  test('bounded worker rejects synchronous runaway without blocking UI isolate',
      skip: !requireRunaway && (!(Platform.isAndroid || Platform.isLinux) || !quickJsAvailable()), () async {
    expect(Platform.isAndroid || Platform.isLinux, isTrue);
    var ticks = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 20), (_) => ticks++);
    addTearDown(timer.cancel);
    final bad = fixtureSourceCode().replaceFirst('class FixtureSource extends ComicSource {',
      'class FixtureSource extends ComicSource { constructor() { super(); while (true) {} }');
    // Ensure the fixture manipulation worked; do not run a live source.
    expect(bad, contains('while (true)'));
    await expectLater(VeneraSession.create(code: bad, data: {}, cookies: VeneraCookieJar(),
      persist: (_, __) async {}, limits: const VeneraLimits(callTimeout: Duration(seconds: 5)),
      runtimeFactory: createVeneraRuntime, networkPolicy: VeneraNetworkPolicy(), sourceId: 'fixture-runaway'),
      throwsVenera('来源同步脚本执行超时'));
    expect(ticks, greaterThan(2));
  }, timeout: const Timeout(Duration(seconds: 12)));

  // Linux's prebuilt libquickjs_c_bridge_plugin.so stubs
  // js_def_malloc_usable_size() to 0, so cumulative allocations only add 8B of
  // overhead each; Android's libfastdev_quickjs_runtime.so links
  // malloc_usable_size(). A single 65 MiB allocation proves JS_SetMemoryLimit(64
  // MiB) is actively bound and enforced on both platforms.
  test('bounded worker enforces native 64 MiB memory limit',
      skip: !requireRunaway && (!(Platform.isAndroid || Platform.isLinux) || !quickJsAvailable()), () async {
    expect(Platform.isAndroid || Platform.isLinux, isTrue);
    final bad = fixtureSourceCode().replaceFirst('class FixtureSource extends ComicSource {',
      'class FixtureSource extends ComicSource { constructor() { super(); new ArrayBuffer(65 * 1024 * 1024); }');
    expect(bad, contains('new ArrayBuffer(65 * 1024 * 1024)'));
    await expectLater(VeneraSession.create(code: bad, data: {}, cookies: VeneraCookieJar(),
      persist: (_, __) async {}, limits: const VeneraLimits(callTimeout: Duration(seconds: 5)),
      runtimeFactory: createVeneraRuntime, networkPolicy: VeneraNetworkPolicy(), sourceId: 'fixture-oom'),
      throwsVenera(RegExp('out of memory', caseSensitive: false)));
  }, timeout: const Timeout(Duration(seconds: 12)));
}
