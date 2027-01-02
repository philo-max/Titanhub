import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'venera_convert.dart';
import 'venera_cookies.dart';
import 'venera_html.dart';
import 'venera_models.dart';
import 'venera_network_policy.dart';

class VeneraLimits {
  const VeneraLimits({
    this.callTimeout = const Duration(seconds: 60),
    this.maxRequests = 300,
    this.requestTimeout = const Duration(seconds: 15),
    this.maxResponseBytes = 5 * 1024 * 1024,
    this.maxTotalBytes = 48 * 1024 * 1024,
    this.maxTimers = 200,
    this.maxDelay = const Duration(seconds: 10),
    this.maxLogs = 50,
  });

  final Duration callTimeout;
  final int maxRequests;
  final Duration requestTimeout;
  final int maxResponseBytes;
  final int maxTotalBytes;
  final int maxTimers;
  final Duration maxDelay;
  final int maxLogs;
}

typedef VeneraSettle = void Function(String id, String json);
typedef VeneraPersist = Future<void> Function(Map<String, dynamic> data, VeneraCookieJar cookies);

const String veneraNeutralUserAgent = 'Titanhub/1.1 (mobile)';

const Set<String> veneraNeutralUserAgentHosts = {'api.mangadex.org'};

const String veneraUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

class VeneraHttpDiagnostic {
  const VeneraHttpDiagnostic({
    required this.status,
    required this.path,
    required this.body,
    required this.headerNames,
    this.serverMessage,
  });

  final int status;
  final String path;
  final String body;
  final List<String> headerNames;
  final String? serverMessage;

  static bool isSuccessStatus(int status) => status >= 200 && status <= 209;

  bool get isFailure => !isSuccessStatus(status);

  String format() {
    final parts = <String>['HTTP $status $path'];
    if (serverMessage != null && serverMessage!.isNotEmpty) parts.add('服务端消息：$serverMessage');
    if (body.isNotEmpty) parts.add('响应体：$body');
    parts.add('已发送请求头：${headerNames.join(', ')}');
    return parts.join('；');
  }

  static const int bodyLimit = 200;

  static final RegExp _bearer = RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*', caseSensitive: false);
  static final RegExp _secretPair = RegExp(
    r'''("?(?:access_?token|refresh_?token|token|authorization|set-cookie|cookie|password|passwd|secret|session_?id|sessionid)"?\s*[:=]\s*)("[^"]*"|[^\s,;&}]+)''',
    caseSensitive: false,
  );

  static String redact(String text) =>
      text.replaceAll(_bearer, 'Bearer ***').replaceAllMapped(_secretPair, (m) => '${m[1]}***');

  static VeneraHttpDiagnostic build({
    required int status,
    required Uri uri,
    required List<int> bytes,
    required Iterable<String> headerNames,
  }) {
    final text = utf8.decode(bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes, allowMalformed: true);
    String? message;
    if (!isSuccessStatus(status)) {
      try {
        final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
        if (decoded is Map) {
          for (final key in const ['message', 'msg', 'detail']) {
            final value = decoded[key];
            if (value is String && value.isNotEmpty) {
              message = redact(value);
              break;
            }
          }
        }
      } catch (_) {}
    }
    final redacted = redact(text.replaceAll(RegExp(r'\s+'), ' ').trim());
    return VeneraHttpDiagnostic(
      status: status,
      path: uri.path.isEmpty ? '/' : uri.path,
      body: redacted.length > bodyLimit ? redacted.substring(0, bodyLimit) : redacted,
      headerNames: headerNames.toList(),
      serverMessage: message,
    );
  }
}

class VeneraHost {
  VeneraHost({
    required this.settle,
    required this.persist,
    Map<String, dynamic>? data,
    VeneraCookieJar? cookies,
    this.limits = const VeneraLimits(),
    Dio? dio,
    VeneraNetworkPolicy? networkPolicy,
  })  : networkPolicy = networkPolicy ?? VeneraNetworkPolicy(),
        data = data ?? {},
        cookies = cookies ?? VeneraCookieJar(),
        _injectedDio = dio {
    _dio = _injectedDio ?? this.networkPolicy.createDio(BaseOptions(
              connectTimeout: limits.requestTimeout,
              receiveTimeout: limits.requestTimeout,
              sendTimeout: limits.requestTimeout,
              followRedirects: false,
              maxRedirects: 5,
              validateStatus: (_) => true,
            ));
  }

  final VeneraSettle settle;
  final VeneraPersist persist;
  final Map<String, dynamic> data;
  final VeneraCookieJar cookies;
  final VeneraLimits limits;
  final Dio? _injectedDio;
  late final Dio _dio;
  final VeneraNetworkPolicy networkPolicy;
  final VeneraHtmlRegistry html = VeneraHtmlRegistry();
  final List<String> logs = [];
  final List<String> messages = [];
  final Set<Timer> _timers = {};
  CancelToken _cancel = CancelToken();
  int requestCount = 0;
  int totalBytes = 0;
  int timerCount = 0;
  bool _closed = false;
  VeneraHttpDiagnostic? lastResponse;
  VeneraHttpDiagnostic? lastFailure;

  void resetBudget() {
    requestCount = 0;
    totalBytes = 0;
    timerCount = 0;
    lastResponse = null;
    lastFailure = null;
    if (_cancel.isCancelled) _cancel = CancelToken();
  }

  void cancelPending() {
    if (!_cancel.isCancelled) _cancel.cancel('已取消');
    for (final timer in _timers.toList()) {
      timer.cancel();
    }
    _timers.clear();
  }

  void close() {
    _closed = true;
    cancelPending();
    html.clear();
    if (_injectedDio == null) _dio.close(force: true);
  }

  String handle(String raw) {
    try {
      final message = jsonDecode(raw) as Map;
      final method = message['m'] as String;
      final payload = Map<String, dynamic>.from(message['p'] as Map? ?? const {});
      final id = message['id'] as String?;
      return jsonEncode({'ok': true, 'v': _dispatch(method, payload, id)});
    } catch (error) {
      return jsonEncode({'ok': false, 'e': '$error'});
    }
  }

  Object? _dispatch(String method, Map<String, dynamic> p, String? id) {
    switch (method) {
      case 'convert':
        return veneraConvert(p);
      case 'html':
        return html.handle('${p['fn']}', p);
      case 'uuid':
        return _uuid();
      case 'load_data':
        return data['${p['key']}'];
      case 'save_data':
        if ({'setting', 'settings'}.contains(p['key'])) throw const VeneraException('用户设置不允许通过 saveData 写入');
        data['${p['key']}'] = p['data'];
        _persist();
        return null;
      case 'delete_data':
        if ({'setting', 'settings'}.contains(p['key'])) throw const VeneraException('用户设置不允许通过 deleteData 删除');
        data.remove('${p['key']}');
        _persist();
        return null;
      case 'load_setting':
        final settings = data['settings'];
        final has = settings is Map && settings.containsKey('${p['key']}');
        return {'has': has, 'value': has ? settings['${p['key']}'] : null};
      case 'isLogged':
        return data['account'] != null;
      case 'cookie':
        return _cookie(p);
      case 'log':
        if (logs.length < limits.maxLogs) logs.add('${p['level']}: ${p['text']}');
        return null;
      case 'ui':
        if (messages.length < limits.maxLogs) messages.add('${p['text']}');
        return null;
      case 'delay':
        _delay(id!, p);
        return null;
      case 'http':
        unawaited(_http(id!, p));
        return null;
    }
    throw VeneraException('需要宿主能力：$method');
  }

  void _persist() {
    if (_closed) return;
    unawaited(persist(data, cookies).catchError((_) {}));
  }

  static final Random _random = Random.secure();

  String _uuid() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int from, int to) => bytes.sublist(from, to).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  Object? _cookie(Map<String, dynamic> p) {
    final uri = Uri.parse('${p['url']}');
    if (!uri.hasScheme || uri.host.isEmpty) throw const VeneraException('Cookie 地址无效');
    switch (p['fn']) {
      case 'set':
        cookies.setForUri(uri, [for (final c in (p['cookies'] as List? ?? const [])) if (c is Map) c]);
        _persist();
        return null;
      case 'get':
        return [for (final c in cookies.forUri(uri)) c.toScript()];
      case 'delete':
        cookies.deleteForUri(uri);
        _persist();
        return null;
    }
    throw const VeneraException('Cookie 操作无效');
  }

  void _delay(String id, Map<String, dynamic> p) {
    if (++timerCount > limits.maxTimers) throw const VeneraException('超过定时器次数上限');
    final ms = ((p['ms'] as num?) ?? 0).toInt().clamp(0, limits.maxDelay.inMilliseconds);
    late final Timer timer;
    timer = Timer(Duration(milliseconds: ms), () {
      _timers.remove(timer);
      if (!_closed) settle(id, jsonEncode({'ok': true, 'v': null}));
    });
    _timers.add(timer);
  }

  static bool isBlockedHost(String host) => VeneraNetworkPolicy.isBlockedHost(host);

  Uri checkUrl(String url) => networkPolicy.checkUrl(url);

  Future<void> _http(String id, Map<String, dynamic> p) async {
    String reply(Object? value, {bool ok = true}) =>
        jsonEncode(ok ? {'ok': true, 'v': value} : {'ok': false, 'e': '$value'});
    final token = _cancel;
    try {
      final result = await _request(p, token);
      if (!_closed && !token.isCancelled && identical(token, _cancel)) {
        settle(id, reply({
          'status': result.status,
          'headers': result.headers,
          'body': p['bytes'] == true ? base64Encode(result.bytes) : utf8.decode(result.bytes, allowMalformed: true),
        }));
      }
    } on DioException catch (error) {
      if (!_closed && !token.isCancelled && identical(token, _cancel)) settle(id, reply(_describe(error), ok: false));
    } catch (error) {
      if (!_closed && !token.isCancelled && identical(token, _cancel)) settle(id, reply(error, ok: false));
    }
  }

  Future<({Uint8List bytes, String? contentType})> fetchImage(String url, Map<String, String> headers) async {
    final result = await _request({'url': url, 'method': 'GET', 'headers': headers}, _cancel)
        .timeout(limits.requestTimeout, onTimeout: () {
      cancelPending();
      throw const VeneraException('图片请求超时');
    });
    if (result.status < 200 || result.status >= 300 || result.bytes.isEmpty) {
      throw VeneraException('图片上游响应异常（HTTP ${result.status}）');
    }
    return (bytes: result.bytes, contentType: result.headers['content-type']);
  }

  Future<({int status, Map<String, String> headers, Uint8List bytes})> _request(
      Map<String, dynamic> p, CancelToken token) async {
      var uri = checkUrl('${p['url']}');
      final headers = <String, dynamic>{
        for (final e in Map<String, dynamic>.from(p['headers'] as Map? ?? const {}).entries)
          if (!{'http_client', 'accept-encoding', 'host', 'proxy-authorization', 'content-length', 'transfer-encoding', 'connection'}.contains(e.key.toLowerCase()))
            e.key: '${e.value}',
      };
      final lower = {for (final k in headers.keys) k.toLowerCase(): k};
      if (!lower.containsKey('user-agent')) {
        headers['User-Agent'] = veneraNeutralUserAgentHosts.contains(uri.host) ? veneraNeutralUserAgent : veneraUserAgent;
      }
      final body = p['body'] as Map?;
      Object? payload;
      if (body != null) {
        switch (body['kind']) {
          case 'text':
            payload = body['value'];
          case 'json':
            payload = jsonEncode(body['value']);
            if (!lower.containsKey('content-type')) headers['Content-Type'] = 'application/json';
          case 'bytes':
            payload = Uint8List.fromList(base64Decode('${body['value']}'));
        }
      }
      var method = '${p['method']}'.toUpperCase();
      late Response<ResponseBody> response;
      late Uint8List bytes;
      for (var redirects = 0;; redirects++) {
        if (++requestCount > limits.maxRequests) {
          throw VeneraException('超过单次调用请求数上限（${limits.maxRequests}）');
        }
        final requestHeaders = Map<String, dynamic>.from(headers)..['Connection'] = 'close';
        final cookieKey = requestHeaders.keys.firstWhere((key) => key.toLowerCase() == 'cookie', orElse: () => 'Cookie');
        final jarCookie = cookies.headerFor(uri);
        if (jarCookie != null) {
          requestHeaders[cookieKey] = requestHeaders.containsKey(cookieKey)
              ? '${requestHeaders[cookieKey]}; $jarCookie' : jarCookie;
        }
        response = await _dio.request<ResponseBody>(
          uri.toString(),
          data: payload,
          cancelToken: token,
          options: Options(method: method, headers: requestHeaders, responseType: ResponseType.stream,
              followRedirects: false, validateStatus: (_) => true),
        );
        bytes = await _readBody(response, token);
        if (token.isCancelled || !identical(token, _cancel)) {
          throw const VeneraException('请求已取消');
        }
        final setCookies = response.headers.map['set-cookie'];
        if (setCookies != null && setCookies.isNotEmpty) {
          cookies.storeFromResponse(uri, setCookies);
          _persist();
        }
        final status = response.statusCode;
        final location = response.headers.value('location');
        final shouldFollow = location != null && {301, 302, 303, 307, 308}.contains(status) &&
            (method == 'GET' || method == 'HEAD' || status == 303);
        if (!shouldFollow) break;
        if (redirects >= 5) throw const VeneraException('来源重定向次数超过限制');
        final next = checkUrl(uri.resolve(location).toString());
        if (uri.scheme == 'https' && next.scheme != 'https') {
          throw const VeneraException('来源重定向不允许从 HTTPS 降级');
        }
        if (next.origin != uri.origin) {
          // Keep only non-credential headers. In particular source-provided
          // custom API keys are not forwarded to another origin.
          headers.removeWhere((key, _) => !{'user-agent', 'accept', 'accept-language'}.contains(key.toLowerCase()));
        }
        if (status == 303 && method != 'HEAD') {
          method = 'GET';
          payload = null;
          headers.removeWhere((key, _) => key.toLowerCase() == 'content-type');
        }
        uri = next;
      }
      final diagnostic = VeneraHttpDiagnostic.build(
        status: response.statusCode ?? 0,
        uri: uri,
        bytes: bytes,
        headerNames: headers.keys,
      );
      lastResponse = diagnostic;
      if (diagnostic.isFailure) lastFailure = diagnostic;
      final responseHeaders = <String, String>{
        for (final e in response.headers.map.entries) e.key.toLowerCase(): e.value.join(','),
      };
      return (status: response.statusCode ?? 0, headers: responseHeaders, bytes: bytes);
  }

  Future<Uint8List> _readBody(Response<ResponseBody> response, CancelToken token) async {
    final stream = response.data;
    if (stream == null) return Uint8List(0);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in stream.stream.timeout(limits.requestTimeout)) {
      if (token.isCancelled || !identical(token, _cancel)) throw const VeneraException('请求已取消');
      totalBytes += chunk.length;
      if (bytes.length + chunk.length > limits.maxResponseBytes) {
        throw const VeneraException('响应超过单个大小上限');
      }
      if (totalBytes > limits.maxTotalBytes) {
        throw const VeneraException('响应累计超过单次调用大小上限');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  String _describe(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
        return '网络请求超时';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.connectionError:
        return '网络不可达';
      default:
        final cause = error.error;
        final detail = cause is VeneraException ? cause.toString() : (cause == null ? (error.message ?? error.type.name) : cause.runtimeType.toString());
        return '网络请求失败：$detail';
    }
  }
}
