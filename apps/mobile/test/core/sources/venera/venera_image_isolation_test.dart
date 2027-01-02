import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:titanhub/core/sources/venera/venera_host.dart';
import 'package:titanhub/core/sources/venera/venera_image_proxy.dart';
import 'package:titanhub/core/sources/venera/venera_network_policy.dart';

import 'venera_test_support.dart';

Future<HttpClientResponse> _get(HttpClient client, String url) async {
  final response = await (await client.getUrl(Uri.parse(url))).close();
  await response.drain<void>();
  return response;
}

void main() {
  final requireRunaway = Platform.environment['TITANHUB_REQUIRE_NATIVE_RUNAWAY'] == '1';

  test('default image proxy refuses destinations outside network policy', () async {
    final proxy = VeneraImageProxy();
    addTearDown(proxy.dispose);
    for (final url in [
      'http://localhost/fixture.jpg',
      'http://127.0.0.1/a.jpg',
      'http://169.254.169.254/a.jpg',
      'http://[::1]/a.jpg',
      'http://[fe80::1]/a.jpg',
      'http://100.64.0.1/a.jpg',
      'http://192.168.50.10:8080/a.jpg',
      'http://user@public.test/a.jpg',
      'file:///etc/passwd',
    ]) {
      await expectLater(
        proxy.register(url: url, headers: const {}, modifyImageScript: ''),
        throwsVenera('请求地址'),
        reason: url,
      );
    }
  });

  test('image proxy enforces exact origin grant and immediately revokes cached LAN images', () async {
    final adapter = FakeAdapter([route('/p1.jpg', (_, __) => FakeReply(Uint8List.fromList([1, 2, 3])))]);
    final policy = VeneraNetworkPolicy(allowedOrigin: 'http://192.168.50.10:8080');
    final proxy = VeneraImageProxy(dio: fakeDio(adapter));
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(proxy.dispose);
    addTearDown(() => client.close(force: true));

    for (final bad in ['http://192.168.50.10/p1.jpg', 'http://192.168.50.11:8080/p1.jpg']) {
      await expectLater(
        proxy.register(url: bad, headers: const {}, modifyImageScript: '', networkPolicy: policy),
        throwsVenera('请求地址'),
        reason: bad,
      );
    }
    final proxyUrl = await proxy.register(
      url: 'http://192.168.50.10:8080/p1.jpg',
      headers: const {},
      modifyImageScript: '',
      networkPolicy: policy,
    );
    expect((await _get(client, proxyUrl)).statusCode, HttpStatus.ok);
    policy.allowedOrigin = null;
    expect((await _get(client, proxyUrl)).statusCode, HttpStatus.badGateway);
  });

  test('image proxy rejects redirect to private IP or loopback before second request', () async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    for (final location in ['http://10.1.2.3/private', 'http://127.0.0.1/admin']) {
      final adapter = FakeAdapter([
        route('/start', (_, __) => FakeReply.text('', status: 302, headers: {'location': [location]})),
      ]);
      final proxy = VeneraImageProxy(dio: fakeDio(adapter));
      addTearDown(proxy.dispose);
      final proxyUrl = await proxy.register(
        url: 'https://img.test/start',
        headers: const {},
        modifyImageScript: '',
      );
      expect((await _get(client, proxyUrl)).statusCode, HttpStatus.badGateway, reason: location);
      expect(adapter.requests, hasLength(1), reason: location);
      expect(adapter.requests.first.followRedirects, isFalse, reason: location);
    }
  });

  test('image proxy strips sensitive headers on cross-origin redirect', () async {
    final adapter = FakeAdapter([
      route('/start', (_, __) => FakeReply.text('', status: 302, headers: {'location': ['https://cdn.other.test/end']})),
      route('/end', (_, __) => FakeReply(Uint8List.fromList([4, 5, 6]))),
    ]);
    final proxy = VeneraImageProxy(dio: fakeDio(adapter));
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(proxy.dispose);
    addTearDown(() => client.close(force: true));
    final proxyUrl = await proxy.register(
      url: 'https://img.test/start',
      headers: const {
        'Authorization': 'Bearer fixture',
        'X-Api-Key': 'fixture',
        'Cookie': 'fixture=1',
        'Referer': 'https://img.test/',
      },
      modifyImageScript: '',
    );
    expect((await _get(client, proxyUrl)).statusCode, HttpStatus.ok);
    expect(adapter.requests, hasLength(2));
    final names = adapter.requests.last.headers.keys.map((k) => k.toLowerCase()).toSet();
    expect(names, isNot(contains('authorization')));
    expect(names, isNot(contains('x-api-key')));
    expect(names, isNot(contains('cookie')));
    expect(names, isNot(contains('referer')));
  });

  test('image proxy rejects HTTPS to HTTP downgrade redirects', () async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    for (final status in [301, 302, 303, 307, 308]) {
      final adapter = FakeAdapter([
        route('/start', (_, __) => FakeReply.text('', status: status, headers: {'location': ['http://img.test/plain.jpg']})),
      ]);
      final proxy = VeneraImageProxy(dio: fakeDio(adapter));
      addTearDown(proxy.dispose);
      final proxyUrl = await proxy.register(
        url: 'https://img.test/start',
        headers: const {},
        modifyImageScript: '',
      );
      expect((await _get(client, proxyUrl)).statusCode, HttpStatus.badGateway, reason: '$status');
      expect(adapter.requests, hasLength(1), reason: '$status');
    }
  });

  test('image proxy enforces streaming maxResponseBytes limit', () async {
    var hits = 0;
    final adapter = FakeAdapter([
      route('/big.jpg', (_, __) {
        hits++;
        return FakeReply(List.filled(4096, 65));
      }),
    ]);
    final proxy = VeneraImageProxy(dio: fakeDio(adapter));
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(proxy.dispose);
    addTearDown(() => client.close(force: true));
    final proxyUrl = await proxy.register(
      url: 'https://img.test/big.jpg',
      headers: const {},
      modifyImageScript: '',
      limits: const VeneraLimits(maxResponseBytes: 1024),
    );
    expect((await _get(client, proxyUrl)).statusCode, HttpStatus.badGateway);
    expect((await _get(client, proxyUrl)).statusCode, HttpStatus.badGateway);
    expect(hits, 2);
  });

  test('image proxy enforces callTimeout on slow image transform', () async {
    final gate = Completer<Uint8List>();
    final adapter = FakeAdapter([route('/p1.jpg', (_, __) => FakeReply(Uint8List.fromList([1, 2, 3])))]);
    final proxy = VeneraImageProxy(
      dio: fakeDio(adapter),
      modifier: (_, __) => gate.future,
    );
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(proxy.dispose);
    addTearDown(() => client.close(force: true));
    final proxyUrl = await proxy.register(
      url: 'https://img.test/p1.jpg',
      headers: const {},
      modifyImageScript: 'function modifyImage(image) { return image; }',
      limits: const VeneraLimits(callTimeout: Duration(milliseconds: 120)),
    );
    expect((await _get(client, proxyUrl)).statusCode, HttpStatus.badGateway);
  });

  test(
    'descriptors cannot allocate beyond pixel or operation budget',
    skip: !requireRunaway && !quickJsAvailable() ? 'QuickJS 本机库不可用' : null,
    () async {
      final png = Uint8List.fromList(img.encodePng(img.Image(width: 2, height: 2)));
      await expectLater(
        runVeneraModifyImage(png, '''
          function modifyImage(image) {
            return Image.empty(8192, 4097);
          }
        '''),
        throwsVenera('像素'),
      );
      await expectLater(
        runVeneraModifyImage(png, '''
          function modifyImage(image) {
            return Image.empty(20000, 1);
          }
        '''),
        throwsVenera('像素'),
      );
      await expectLater(
        runVeneraModifyImage(png, '''
          function modifyImage(image) {
            for (var i = 0; i < 4097; i++) {
              void image.width;
            }
            return image;
          }
        '''),
        throwsVenera('操作次数'),
      );
    },
  );

  test(
    'image modifyImage bounded worker rejects synchronous runaway without blocking UI isolate',
    skip: !requireRunaway && (!(Platform.isAndroid || Platform.isLinux) || !quickJsAvailable()),
    () async {
      expect(Platform.isAndroid || Platform.isLinux, isTrue);
      final png = Uint8List.fromList(img.encodePng(img.Image(width: 2, height: 2)));
      var ticks = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 20), (_) => ticks++);
      addTearDown(timer.cancel);
      await expectLater(
        runVeneraModifyImage(
          png,
          'function modifyImage(image) { while (true) {} }',
          timeout: const Duration(seconds: 5),
        ),
        throwsVenera('来源同步脚本执行超时'),
      );
      expect(ticks, greaterThan(2));
    },
    timeout: const Timeout(Duration(seconds: 12)),
  );
}
