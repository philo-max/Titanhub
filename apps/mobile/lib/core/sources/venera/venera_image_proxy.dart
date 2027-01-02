import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:image/image.dart' as img;

import 'venera_host.dart';
import 'venera_models.dart';
import 'venera_network_policy.dart';
import 'venera_runtime_guard.dart';

const _maxImagePixels = 32 * 1024 * 1024;
const _maxImageOperations = 4096;

void _checkImagePixels(int width, int height) {
  if (width < 1 || height < 1 || width > 16384 || height > 16384 ||
      width * height > _maxImagePixels) {
    throw const VeneraException('图片像素超过限制');
  }
}

int _toInt(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    return int.tryParse(value) ?? double.tryParse(value)?.toInt() ?? fallback;
  }
  return fallback;
}

/// Pure-Dart image buffer registry implementing Venera's JS `Image` host API.
class VeneraImageRegistry {
  VeneraImageRegistry(img.Image initial) {
    _images[1] = initial;
  }

  final Map<int, img.Image> _images = {};
  int _nextKey = 2;

  img.Image? get(int key) => _images[key];

  int _alloc(img.Image image) {
    final key = _nextKey++;
    _images[key] = image;
    return key;
  }

  dynamic dispatch(Map<String, dynamic> msg) {
    final fn = msg['function'] as String?;
    final key = _toInt(msg['key']);
    switch (fn) {
      case 'empty':
        final w = _toInt(msg['width'], 1).clamp(1, 16384);
        final h = _toInt(msg['height'], 1).clamp(1, 16384);
        return _alloc(img.Image(width: w, height: h, numChannels: 4));
      case 'getWidth':
        return _images[key]?.width ?? 0;
      case 'getHeight':
        return _images[key]?.height ?? 0;
      case 'copyRange':
        final src = _images[key];
        if (src == null) return null;
        final x = _toInt(msg['x']).clamp(0, src.width);
        final y = _toInt(msg['y']).clamp(0, src.height);
        final w = _toInt(msg['width']).clamp(1, src.width - x);
        final h = _toInt(msg['height']).clamp(1, src.height - y);
        return _alloc(img.copyCrop(src, x: x, y: y, width: w, height: h));
      case 'copyAndRotate90':
        final src = _images[key];
        if (src == null) return null;
        return _alloc(img.copyRotate(src, angle: 90));
      case 'fillImageAt':
        final dst = _images[key];
        final srcKey = _toInt(msg['image']);
        final src = _images[srcKey];
        if (dst == null || src == null) return null;
        img.compositeImage(
          dst,
          src,
          dstX: _toInt(msg['x']),
          dstY: _toInt(msg['y']),
          blend: img.BlendMode.direct,
        );
        return null;
      case 'fillImageRangeAt':
        final dst = _images[key];
        final srcKey = _toInt(msg['image']);
        final src = _images[srcKey];
        if (dst == null || src == null) return null;
        final w = _toInt(msg['width']);
        final h = _toInt(msg['height']);
        img.compositeImage(
          dst,
          src,
          dstX: _toInt(msg['x']),
          dstY: _toInt(msg['y']),
          dstW: w,
          dstH: h,
          srcX: _toInt(msg['srcX']),
          srcY: _toInt(msg['srcY']),
          srcW: w,
          srcH: h,
          blend: img.BlendMode.direct,
        );
        return null;
    }
    return null;
  }
}

/// Virtual image registry that tracks dimensions and records pixel operations
/// during QuickJS execution so heavy decode/composite/encode runs in a background
/// isolate without blocking the UI thread.
class _VirtualImageRecorder {
  _VirtualImageRecorder(int width, int height) {
    _dims[1] = (width, height);
  }

  final Map<int, (int w, int h)> _dims = {};
  final List<Map<String, dynamic>> ops = [];
  int _nextKey = 2;
  int _allocatedPixels = 0;
  int _operations = 0;

  int _alloc(int w, int h) {
    _checkImagePixels(w, h);
    _allocatedPixels += w * h;
    if (_allocatedPixels > 2 * _maxImagePixels) {
      throw const VeneraException('图片累计像素超过限制');
    }
    final key = _nextKey++;
    _dims[key] = (w, h);
    return key;
  }

  dynamic dispatch(Map<String, dynamic> msg) {
    if (++_operations > _maxImageOperations) {
      throw const VeneraException('图片转换操作次数超过限制');
    }
    final fn = msg['function'] as String?;
    final key = _toInt(msg['key']);
    switch (fn) {
      case 'empty':
        final rawW = _toInt(msg['width'], 0);
        final rawH = _toInt(msg['height'], 0);
        _checkImagePixels(rawW, rawH);
        ops.add({'function': 'empty', 'width': rawW, 'height': rawH});
        return _alloc(rawW, rawH);
      case 'getWidth':
        return _dims[key]?.$1 ?? 0;
      case 'getHeight':
        return _dims[key]?.$2 ?? 0;
      case 'copyRange':
        final src = _dims[key];
        if (src == null) return null;
        final x = _toInt(msg['x']);
        final y = _toInt(msg['y']);
        final rawW = _toInt(msg['width'], 0);
        final rawH = _toInt(msg['height'], 0);
        _checkImagePixels(rawW, rawH);
        ops.add({
          'function': 'copyRange',
          'key': key,
          'x': x,
          'y': y,
          'width': rawW,
          'height': rawH,
        });
        return _alloc(rawW, rawH);
      case 'copyAndRotate90':
        final src = _dims[key];
        if (src == null) return null;
        ops.add({'function': 'copyAndRotate90', 'key': key});
        return _alloc(src.$2, src.$1);
      case 'fillImageAt':
        ops.add({
          'function': 'fillImageAt',
          'key': key,
          'x': _toInt(msg['x']),
          'y': _toInt(msg['y']),
          'image': _toInt(msg['image']),
        });
        return null;
      case 'fillImageRangeAt':
        _checkImagePixels(_toInt(msg['width']), _toInt(msg['height']));
        ops.add({
          'function': 'fillImageRangeAt',
          'key': key,
          'x': _toInt(msg['x']),
          'y': _toInt(msg['y']),
          'image': _toInt(msg['image']),
          'srcX': _toInt(msg['srcX']),
          'srcY': _toInt(msg['srcY']),
          'width': _toInt(msg['width']),
          'height': _toInt(msg['height']),
        });
        return null;
    }
    return null;
  }
}

const String _imageJsShim = r'''
function __veneraImgCall(payload) {
  var raw = sendMessage('__venera_img__', JSON.stringify(payload));
  if (typeof raw === 'string') {
    try {
      var parsed = JSON.parse(raw);
      if (parsed && typeof parsed === 'object' && Object.prototype.hasOwnProperty.call(parsed, 'v')) {
        return parsed.v;
      }
      return parsed;
    } catch (_) {
      return raw;
    }
  }
  if (raw && typeof raw === 'object' && Object.prototype.hasOwnProperty.call(raw, 'v')) {
    return raw.v;
  }
  return raw;
}
class Image {
  constructor(key) { this.key = Number(key); }
  static empty(width, height) {
    var k = __veneraImgCall({
      function: 'empty', width: Number(width), height: Number(height)
    });
    return new Image(k);
  }
  get width() {
    return Number(__veneraImgCall({
      function: 'getWidth', key: this.key
    }));
  }
  get height() {
    return Number(__veneraImgCall({
      function: 'getHeight', key: this.key
    }));
  }
  copyRange(x, y, width, height) {
    var k = __veneraImgCall({
      function: 'copyRange', key: this.key,
      x: Number(x), y: Number(y), width: Number(width), height: Number(height)
    });
    return k == null ? null : new Image(k);
  }
  copyAndRotate90() {
    var k = __veneraImgCall({
      function: 'copyAndRotate90', key: this.key
    });
    return k == null ? null : new Image(k);
  }
  fillImageAt(x, y, image) {
    __veneraImgCall({
      function: 'fillImageAt', key: this.key,
      x: Number(x), y: Number(y), image: Number(image.key)
    });
  }
  fillImageRangeAt(x, y, image, srcX, srcY, width, height) {
    __veneraImgCall({
      function: 'fillImageRangeAt', key: this.key,
      x: Number(x), y: Number(y), image: Number(image.key),
      srcX: Number(srcX), srcY: Number(srcY),
      width: Number(width), height: Number(height)
    });
  }
}
''';

(int, int)? _probeImageDimensions(Uint8List rawBytes) {
  final decoder = img.findDecoderForData(rawBytes);
  if (decoder != null) {
    final info = decoder.startDecode(rawBytes);
    if (info != null && info.width > 0 && info.height > 0) {
      return (info.width, info.height);
    }
  }
  return null;
}

Uint8List _replayOpsInIsolate(
  Uint8List rawBytes,
  List<Map<String, dynamic>> ops,
  int outKey,
) {
  final decoded = img.decodeImage(rawBytes);
  if (decoded == null) {
    throw StateError('无法解码图片字节 (${rawBytes.length} bytes)');
  }
  if (ops.isEmpty) {
    return Uint8List.fromList(img.encodeJpg(decoded, quality: 92));
  }
  final registry = VeneraImageRegistry(decoded);
  for (final op in ops) {
    registry.dispatch(op);
  }
  final outImage = registry.get(outKey) ?? decoded;
  return Uint8List.fromList(img.encodeJpg(outImage, quality: 92));
}

/// Runs a Venera `modifyImage(image)` JS script on [rawBytes] and returns
/// re-encoded JPEG bytes, entirely outside the application isolate.
Future<Uint8List> runVeneraModifyImage(
  Uint8List rawBytes,
  String script, {
  Duration? timeout,
}) =>
    _runImageWorker(rawBytes, script, timeout ?? const VeneraLimits().callTimeout);

int _quarantinedImageWorkers = 0;

Future<Uint8List> _runImageWorker(Uint8List rawBytes, String script, Duration timeout) async {
  if (_quarantinedImageWorkers >= 3) {
    throw const VeneraException('异常图片转换尚未退出');
  }
  final result = ReceivePort();
  final exit = ReceivePort();
  var quarantined = false;
  var exited = false;
  final reply = Completer<Uint8List>();
  unawaited(reply.future.then<void>((_) {}, onError: (_) {}));
  result.listen((message) {
    if (reply.isCompleted) return;
    if (message is TransferableTypedData) {
      reply.complete(message.materialize().asUint8List());
    } else {
      reply.completeError(VeneraException(message is String ? message : '图片转换运行时异常退出'));
    }
  });
  exit.listen((_) {
    exited = true;
    if (quarantined) _quarantinedImageWorkers--;
    if (!reply.isCompleted) {
      reply.completeError(const VeneraException('图片转换运行时已退出'));
    }
    exit.close();
  });
  final isolate = await Isolate.spawn(
    _modifyImageWorker,
    (result.sendPort, TransferableTypedData.fromList([rawBytes]), script),
    onError: result.sendPort,
    onExit: exit.sendPort,
  ).catchError((Object error) {
    exit.close();
    result.close();
    throw error;
  });
  try {
    return await reply.future.timeout(timeout);
  } on TimeoutException {
    if (!exited) {
      quarantined = true;
      _quarantinedImageWorkers++;
      isolate.kill(priority: Isolate.immediate);
    }
    throw const VeneraException('图片转换执行超时，已终止');
  } finally {
    result.close();
  }
}

void _modifyImageWorker((SendPort, TransferableTypedData, String) request) {
  final (send, bytes, script) = request;
  try {
    final output = _modifyImage(bytes.materialize().asUint8List(), script);
    send.send(TransferableTypedData.fromList([output]));
  } catch (error) {
    send.send('$error');
  }
}

Uint8List _modifyImage(Uint8List rawBytes, String script) {
  final dims = _probeImageDimensions(rawBytes);
  if (dims == null) {
    throw StateError('无法解码图片字节 (${rawBytes.length} bytes)');
  }
  _checkImagePixels(dims.$1, dims.$2);
  final recorder = _VirtualImageRecorder(dims.$1, dims.$2);
  final runtime = createBoundedVeneraRuntime();
  late int outKey;
  Object? bridgeError;
    try {
      runtime.onMessage('__venera_img__', (dynamic args) {
        if (bridgeError != null) return '{"v":null}';
        try {
          final Map<String, dynamic> map;
          if (args is String) {
            if (args.length > 1024) {
              throw const VeneraException('图片转换参数超过限制');
            }
            final decoded = jsonDecode(args);
            if (decoded is! Map) {
              throw const VeneraException('图片转换参数超过限制');
            }
            map = Map<String, dynamic>.from(decoded);
          } else if (args is Map) {
            map = Map<String, dynamic>.from(args);
            if (jsonEncode(map).length > 1024) {
              throw const VeneraException('图片转换参数超过限制');
            }
          } else {
            throw const VeneraException('图片转换参数超过限制');
          }
          return jsonEncode({'v': recorder.dispatch(map)});
        } catch (error) {
          bridgeError = error;
          return '{"v":null}';
        }
      });
      final res = runtime.evaluate('''
        $_imageJsShim
        ;
        $script
        ;
        (function() {
          var input = new Image(1);
          var out = modifyImage(input);
          return out && out.key ? out.key : 1;
        })();
      ''');
      if (bridgeError != null) throw bridgeError!;
      if (res.isError) {
        throw StateError('modifyImage 执行失败: ${res.stringResult}');
      }
      outKey = _toInt(res.stringResult.trim(), 1);
    } finally {
      runtime.dispose();
    }
  return _replayOpsInIsolate(rawBytes, recorder.ops, outKey);
}

class _ProxyEntry {
  const _ProxyEntry({
    required this.url,
    required this.headers,
    required this.modifyImageScript,
    required this.policy,
    required this.limits,
    this.dio,
  });

  final String url;
  final Map<String, String> headers;
  final String modifyImageScript;
  final VeneraNetworkPolicy policy;
  final VeneraLimits limits;
  final Dio? dio;
}

typedef _ImageResponse = ({Uint8List bytes, String mime, String? grant});

typedef ImageModifier = Future<Uint8List> Function(Uint8List raw, String script);

/// Loopback HTTP proxy that downloads Venera images under the source policy,
/// applies optional `modifyImage` descrambling, and serves image bytes to
/// `CachedNetworkImage` / `MangaReaderScreen`.
class VeneraImageProxy {
  VeneraImageProxy({
    Dio? dio,
    ImageModifier? modifier,
    int maxCacheEntries = 24,
  })  : _dio = dio,
        _modifier = modifier,
        _maxCacheEntries = maxCacheEntries;

  static final VeneraImageProxy instance = VeneraImageProxy();

  final Dio? _dio;
  final ImageModifier? _modifier;
  final int _maxCacheEntries;
  final Map<String, _ProxyEntry> _entries = {};
  final LinkedHashMap<String, _ImageResponse> _cache = LinkedHashMap();
  final Map<String, Future<_ImageResponse>> _inflight = {};
  final Random _random = Random.secure();
  Future<HttpServer>? _starting;
  int _cachedBytes = 0;

  HttpServer? _server;
  Future<HttpServer> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(_handleRequest);
    return server;
  }

  Future<String> register({
    required String url,
    required Map<String, String> headers,
    required String modifyImageScript,
    VeneraNetworkPolicy? networkPolicy,
    VeneraLimits limits = const VeneraLimits(),
    Dio? dio,
  }) async {
    final policy = networkPolicy ?? VeneraNetworkPolicy();
    policy.checkUrl(url);
    final starting = _starting ??= _start();
    late final int port;
    try {
      port = (await starting).port;
    } catch (_) {
      if (identical(_starting, starting)) _starting = null;
      rethrow;
    }
    final id = base64UrlEncode(List<int>.generate(18, (_) => _random.nextInt(256)));
    if (_entries.length >= 400) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      _removeCached(oldest);
    }
    _entries[id] = _ProxyEntry(
      url: url,
      headers: Map.unmodifiable(headers),
      modifyImageScript: modifyImageScript,
      policy: policy,
      limits: limits,
      dio: dio,
    );
    return 'http://127.0.0.1:$port/img/$id.jpg';
  }

  void _removeCached(String id) {
    _cachedBytes -= _cache.remove(id)?.bytes.length ?? 0;
  }

  Future<_ImageResponse> _fetchAndModify(String id, _ProxyEntry entry) async {
    final grant = entry.policy.allowedOrigin;
    final host = VeneraHost(
      settle: (_, __) {},
      persist: (_, __) async {},
      limits: entry.limits,
      dio: entry.dio ?? _dio,
      networkPolicy: entry.policy,
    );
    final ({Uint8List bytes, String? contentType}) upstream;
    try {
      upstream = await host.fetchImage(entry.url, entry.headers);
    } finally {
      host.close();
    }
    final script = entry.modifyImageScript;
    final bytes = script.isEmpty
        ? upstream.bytes
        : await (_modifier != null
            ? _modifier!.call(upstream.bytes, script).timeout(
                  entry.limits.callTimeout,
                  onTimeout: () => throw const VeneraException('图片转换执行超时，已终止'),
                )
            : _runImageWorker(upstream.bytes, script, entry.limits.callTimeout));
    final declaredType = upstream.contentType?.split(';').first.trim().toLowerCase();
    final mime = script.isNotEmpty ? 'image/jpeg' :
        const {'image/avif', 'image/bmp', 'image/gif', 'image/heic', 'image/heif', 'image/jpeg',
          'image/png', 'image/tiff', 'image/webp', 'image/x-icon'}.contains(declaredType)
            ? declaredType! : 'application/octet-stream';
    final response = (bytes: bytes, mime: mime, grant: grant);
    final maxCacheBytes = const VeneraLimits().maxTotalBytes;
    if (_maxCacheEntries > 0 && bytes.length <= maxCacheBytes && identical(_entries[id], entry) &&
        grant == entry.policy.allowedOrigin) {
      while (_cache.isNotEmpty && (_cache.length >= _maxCacheEntries ||
          _cachedBytes + bytes.length > maxCacheBytes)) {
        _removeCached(_cache.keys.first);
      }
      _cache[id] = response;
      _cachedBytes += bytes.length;
    }
    return response;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      final match = RegExp(r'^/img/([A-Za-z0-9_-]{24})\.jpg$').firstMatch(path);
      final id = match?.group(1);
      final entry = _entries[id];
      if (request.method != 'GET' || id == null || entry == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      entry.policy.checkUrl(entry.url);
      final cached = _cache[id];
      final _ImageResponse image;
      if (cached != null && cached.grant == entry.policy.allowedOrigin) {
        image = cached;
      } else {
        _removeCached(id);
        final future = _inflight.putIfAbsent(id, () => _fetchAndModify(id, entry));
        try {
          image = await future;
        } finally {
          if (identical(_inflight[id], future)) _inflight.remove(id);
        }
      }
      if (image.grant != entry.policy.allowedOrigin || !identical(_entries[id], entry)) {
        throw const VeneraException('图片请求授权已变更');
      }
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.set(HttpHeaders.contentTypeHeader, image.mime)
        ..headers.set('X-Content-Type-Options', 'nosniff')
        ..add(image.bytes);
      await request.response.close();
    } catch (e) {
      debugPrint('[VeneraImageProxy] image request failed: ${e.runtimeType}');
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
    }
  }

  Future<void> dispose() async {
    await _starting?.then<void>((_) {}, onError: (_) {});
    await _server?.close(force: true);
    _server = null;
    _starting = null;
    _entries.clear();
    _cache.clear();
    _cachedBytes = 0;
    _inflight.clear();
  }
}
