import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';

import 'venera_cookies.dart';
import 'venera_engine.dart';
import 'venera_host.dart';
import 'venera_models.dart';
import 'venera_network_policy.dart';
import 'venera_runtime_guard.dart';

/// A source's production engine lives on a dedicated Dart isolate. The UI
/// isolate owns storage and credentials; JSON snapshots are the only state
/// exchanged. Test fixtures may inject an in-process transport/runtime.
abstract class VeneraSession {
  Map<String, dynamic> get data;
  VeneraCookieJar get cookies;
  List<String> get logs;
  bool get isUsable;
  Future<Object?> call(String method, [List<Object?> args = const [], CancelToken? cancelToken]);
  Future<void> waitForRetirement();
  Future<void> persistState();
  Future<void> setAllowedOrigin(String? origin);
  void cancel();
  void dispose();

  static Future<VeneraSession> create({
    required String code,
    required Map<String, dynamic> data,
    required VeneraCookieJar cookies,
    required VeneraPersist persist,
    required VeneraLimits limits,
    required VeneraRuntimeFactory runtimeFactory,
    required VeneraNetworkPolicy networkPolicy,
    String? sourceId,
    Dio? dio,
  }) async {
    if (dio != null || runtimeFactory != createVeneraRuntime) {
      final inline = await VeneraEngine.create(code: code, data: data, cookies: cookies,
          persist: persist, limits: limits, networkPolicy: networkPolicy, runtimeFactory: runtimeFactory, dio: dio);
      return _InlineSession(inline);
    }
    return _WorkerSession.start(code, data, cookies, persist, limits, networkPolicy.allowedOrigin, sourceId ?? 'anonymous');
  }
}

class _InlineSession implements VeneraSession {
  _InlineSession(this.engine);
  final VeneraEngine engine;
  @override Map<String, dynamic> get data => engine.host.data;
  @override VeneraCookieJar get cookies => engine.host.cookies;
  @override List<String> get logs => engine.host.logs;
  @override bool get isUsable => engine.isUsable;
  @override Future<Object?> call(String method, [List<Object?> args = const [], CancelToken? cancelToken]) => engine.call(method, args, cancelToken);
  @override Future<void> waitForRetirement() async {}
  @override Future<void> persistState() => engine.host.persist(data, cookies);
  @override Future<void> setAllowedOrigin(String? origin) async { engine.host.networkPolicy.allowedOrigin = origin; }
  @override void cancel() => engine.cancel();
  @override void dispose() => engine.dispose();
}

List<Map<String, dynamic>> _cookieJson(VeneraCookieJar jar) => [for (final c in jar.all) c.toJson()];
VeneraCookieJar _jar(Object? json) => VeneraCookieJar([for (final c in json as List) VeneraCookie.fromJson(c as Map)]);
Map<String, Object?> _snapshot(VeneraHost host) => {
  'data': host.data, 'cookies': _cookieJson(host.cookies), 'logs': host.logs,
};

Map<String, Object?> _error(Object e) => {
  'message': e.toString(),
  if (e is VeneraSourceException) ...{'source': true, 'httpStatus': e.httpStatus, 'loginSignal': e.loginSignal, 'businessSignal': e.businessSignal},
};
Object _decodeError(Map error) => error['source'] == true
    ? VeneraSourceException('${error['message']}', httpStatus: error['httpStatus'] as int?,
        loginSignal: error['loginSignal'] == true, businessSignal: error['businessSignal'] == true)
    : VeneraException('${error['message']}');

class _WorkerSession implements VeneraSession {
  _WorkerSession(this.data, this.cookies, this._persist, this._limits, this.sourceId);
  @override Map<String, dynamic> data;
  @override VeneraCookieJar cookies;
  @override List<String> logs = [];
  final VeneraPersist _persist;
  final VeneraLimits _limits;
  final String sourceId;
  final ReceivePort _port = ReceivePort();
  final ReceivePort _exitPort = ReceivePort();
  final ReceivePort _errorPort = ReceivePort();
  final Completer<SendPort> _ready = Completer<SendPort>();
  final Completer<void> _exited = Completer<void>();
  final Map<int, Completer<Object?>> _pending = {};
  Future<void> _serial = Future.value();
  Isolate? _isolate;
  SendPort? _target;
  bool _closed = false;
  int _sequence = 0;
  // If a platform's native JS call is uninterruptible, do not spawn repeated
  // runaway workers. The timed-out source stays quarantined until worker exit.
  static final Set<String> _quarantined = {};
  static const int _maxQuarantined = 3;
  Timer? _killTimer;

  static Future<_WorkerSession> start(String code, Map<String, dynamic> data,
      VeneraCookieJar cookies, VeneraPersist persist, VeneraLimits limits,
      String? allowedOrigin, String sourceId) async {
    if (_quarantined.contains(sourceId) || _quarantined.length >= _maxQuarantined) {
      throw const VeneraException('异常来源运行时尚未退出，请重启应用后重试');
    }
    final session = _WorkerSession(data, cookies, persist, limits, sourceId);
    unawaited(session._ready.future.then<void>((_) {}, onError: (_) {}));
    session._port.listen(session._message);
    session._errorPort.listen((_) => session._stop(const VeneraException('来源运行时异常退出')));
    session._exitPort.listen((_) {
      if (!session._exited.isCompleted) session._exited.complete();
      _quarantined.remove(sourceId);
      session._killTimer?.cancel();
      session._stop(const VeneraException('来源运行时已退出'), exited: true);
      session._exitPort.close();
      session._errorPort.close();
    });
    try {
      session._isolate = await Isolate.spawn(_veneraWorker, {
        'send': session._port.sendPort, 'code': code, 'data': data, 'cookies': _cookieJson(cookies),
        'limits': limits, 'origin': allowedOrigin,
      }, onExit: session._exitPort.sendPort, onError: session._errorPort.sendPort);
      session._target = await session._ready.future.timeout(limits.callTimeout);
      return session;
    } on TimeoutException {
      session._stop(const VeneraException('来源加载超时，已终止'));
      throw const VeneraException('来源加载超时，已终止');
    } catch (_) {
      session._stop(const VeneraException('来源加载失败'));
      rethrow;
    }
  }

  void _applySnapshot(Map message) {
    if (message['data'] is Map) data = Map<String, dynamic>.from(message['data'] as Map);
    if (message['cookies'] is List) cookies = _jar(message['cookies']);
    if (message['logs'] is List) logs = List<String>.from(message['logs'] as List);
  }

  void _message(dynamic message) {
    if (_closed || message is! Map) return;
    switch (message['type']) {
      case 'ready':
        _applySnapshot(message);
        if (!_ready.isCompleted) _ready.complete(message['target'] as SendPort);
      case 'fatal':
        final error = _decodeError(message['error'] as Map);
        if (!_ready.isCompleted) _ready.completeError(error);
        _stop(error);
      case 'persist':
        _applySnapshot(message);
        unawaited(_persist(Map<String, dynamic>.from(data), _jar(_cookieJson(cookies))).catchError((_) {}));
      case 'reply':
        _applySnapshot(message);
        final pending = _pending.remove(message['id']);
        if (pending == null || pending.isCompleted) return;
        if (message['error'] is Map) {
          pending.completeError(_decodeError(message['error'] as Map));
        } else {
          pending.complete(message['value']);
        }
        if (message['usable'] == false) _stop(const VeneraException('来源运行时已终止，请重试'));
    }
  }

  @override bool get isUsable => !_closed;

  Future<Object?> _request(Map<String, Object?> request, [CancelToken? cancelToken]) {
    final complete = Completer<Object?>();
    _serial = _serial.catchError((_) {}).then((_) async {
      final cancelled = cancelToken?.cancelError;
      if (cancelled != null) {
        complete.completeError(cancelled);
        return;
      }
      if (_closed) {
        complete.completeError(const VeneraException('来源运行时已终止，请重试'));
        return;
      }
      final id = ++_sequence;
      final pending = Completer<Object?>();
      _pending[id] = pending;
      _target!.send({...request, 'id': id});
      Timer? cancellationWatchdog;
      cancelToken?.whenCancel.then((error) {
        if (!identical(_pending[id], pending)) return;
        _target!.send({'type': 'cancel', 'id': id});
        cancellationWatchdog = Timer(const Duration(milliseconds: 500), () {
          if (identical(_pending[id], pending)) _stop(error);
        });
      });
      try {
        complete.complete(await pending.future.timeout(_limits.callTimeout));
      } on TimeoutException {
        const error = VeneraException('来源执行超时，已终止');
        _pending.remove(id);
        complete.completeError(error);
        _stop(error);
      } catch (error) {
        complete.completeError(error);
      } finally {
        cancellationWatchdog?.cancel();
      }
    });
    return complete.future;
  }

  @override Future<Object?> call(String method, [List<Object?> args = const [], CancelToken? cancelToken]) =>
      _request({'type': 'call', 'method': method, 'args': args}, cancelToken);

  @override Future<void> waitForRetirement() =>
      _exited.future.timeout(const Duration(milliseconds: 750), onTimeout: () {});

  @override Future<void> persistState() async {
    // Copy before entering the queue; the storage commit is acknowledged first.
    final nextData = Map<String, dynamic>.from(jsonDecode(jsonEncode(data)) as Map);
    final nextCookies = _jar(_cookieJson(cookies));
    await _persist(nextData, nextCookies);
    await _request({'type': 'state', 'data': nextData, 'cookies': _cookieJson(nextCookies)});
  }

  @override Future<void> setAllowedOrigin(String? origin) async {
    await _request({'type': 'origin', 'origin': origin});
  }

  @override void cancel() => _stop(const VeneraException('已取消'));
  @override void dispose() => _stop(const VeneraException('来源运行时已终止'));

  void _stop(Object error, {bool exited = false}) {
    if (_closed) return;
    _closed = true;
    if (!_ready.isCompleted) _ready.completeError(error);
    for (final pending in _pending.values) {
      if (!pending.isCompleted) pending.completeError(error);
    }
    _pending.clear();
    _port.close();
    if (!exited && _isolate != null) {
      _quarantined.add(sourceId);
      _target?.send({'type': 'stop'});
      _killTimer = Timer(const Duration(milliseconds: 500), () => _isolate?.kill(priority: Isolate.immediate));
    } else {
      _exitPort.close();
      _errorPort.close();
    }
  }
}

Future<void> _veneraWorker(Map<String, Object?> args) async {
  final send = args['send'] as SendPort;
  final receive = ReceivePort();
  VeneraEngine? engine;
  try {
    final worker = await VeneraEngine.create(
      code: args['code'] as String,
      data: Map<String, dynamic>.from(args['data'] as Map),
      cookies: _jar(args['cookies']),
      limits: args['limits'] as VeneraLimits,
      runtimeFactory: createBoundedVeneraRuntime,
      networkPolicy: VeneraNetworkPolicy(allowedOrigin: args['origin'] as String?),
      persist: (data, cookies) async {
        send.send({'type': 'persist', 'data': data, 'cookies': _cookieJson(cookies)});
      },
    );
    engine = worker;
    send.send({'type': 'ready', 'target': receive.sendPort, ..._snapshot(worker.host)});
    final calls = <int, CancelToken>{};
    // Parent serializes requests. Stop remains able to cancel pending host IO.
    receive.listen((dynamic raw) async {
      final request = raw as Map;
      final type = request['type'];
      if (type == 'cancel') {
        calls[request['id']]?.cancel('搜索已取消');
        return;
      }
      if (type == 'stop') {
        worker.cancel();
        worker.dispose();
        receive.close();
        return;
      }
      try {
        Object? value;
        if (type == 'call') {
          final id = request['id'] as int;
          final token = calls[id] = CancelToken();
          try {
            value = await worker.call(request['method'] as String, List<Object?>.from(request['args'] as List), token);
          } finally {
            calls.remove(id);
          }
        } else if (type == 'state') {
          worker.host.data..clear()..addAll(Map<String, dynamic>.from(request['data'] as Map));
          worker.host.cookies.clear();
          for (final cookie in _jar(request['cookies']).all) { worker.host.cookies.set(cookie); }
        } else if (type == 'origin') {
          worker.host.networkPolicy.allowedOrigin = request['origin'] as String?;
        } else {
          throw const VeneraException('非法运行时操作');
        }
        send.send({'type': 'reply', 'id': request['id'], 'value': value, 'usable': worker.isUsable, ..._snapshot(worker.host)});
      } catch (error) {
        send.send({'type': 'reply', 'id': request['id'], 'error': _error(error), 'usable': worker.isUsable, ..._snapshot(worker.host)});
      }
    });
  } catch (error) {
    receive.close();
    engine?.dispose();
    send.send({'type': 'fatal', 'error': _error(error)});
  }
}
