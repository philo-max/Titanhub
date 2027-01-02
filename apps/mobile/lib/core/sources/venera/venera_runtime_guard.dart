import 'dart:ffi';
import 'dart:io';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_js/quickjs/ffi.dart' as qjs;

import 'venera_models.dart';

// flutter_js 0.8.7's Android bridge accepts a timeout argument, but does not
// start its native timeout clock in jsEval/executePendingJob. Bind the actual
// QuickJS interrupt API when exported; the isolate watchdog remains mandatory
// on every platform. Keep flutter_js pinned and re-verify on dependency bumps.
typedef _NativeInterrupt = Int32 Function(Pointer<qjs.JSRuntime>, Pointer<Void>);
typedef _NativeSetInterrupt = Void Function(Pointer<qjs.JSRuntime>,
    Pointer<NativeFunction<_NativeInterrupt>>, Pointer<Void>);
typedef _SetInterrupt = void Function(Pointer<qjs.JSRuntime>,
    Pointer<NativeFunction<_NativeInterrupt>>, Pointer<Void>);
typedef _NativeSetMemoryLimit = Void Function(Pointer<qjs.JSRuntime>, Size);
typedef _SetMemoryLimit = void Function(Pointer<qjs.JSRuntime>, int);

final Stopwatch _clock = Stopwatch()..start();
final Map<int, int> _deadlines = {};
final Set<int> _interrupted = {};

int _interrupt(Pointer<qjs.JSRuntime> runtime, Pointer<Void> _) {
  final deadline = _deadlines[runtime.address];
  if (deadline == null || _clock.elapsedMicroseconds < deadline) return 0;
  _interrupted.add(runtime.address);
  return 1;
}

class _GuardedRuntime extends QuickJsRuntime2 {
  // flutter_js 0.8.7 looks up `jsSetMemoryLimit`, which neither Linux nor
  // Android QuickJS libraries export. Apply `JS_SetMemoryLimit` directly in
  // createBoundedVeneraRuntime instead.
  _GuardedRuntime() : super(stackSize: 1024 * 1024);
  Pointer<qjs.JSRuntime>? _pointer;
  // Android links malloc_usable_size() for cumulative 64 MiB tracking; the
  // prebuilt Linux test .so stubs js_def_malloc_usable_size() to 0, enforcing
  // only single allocations exceeding 64 MiB (plus 8B per prior allocation).
  static const int maxMemoryBytes = 64 * 1024 * 1024;
  static const Duration maxSlice = Duration(seconds: 2);

  T _slice<T>(T Function() action) {
    final pointer = _pointer;
    if (pointer == null) return action(); // trusted flutter_js initialization
    final address = pointer.address;
    _interrupted.remove(address);
    _deadlines[address] = _clock.elapsedMicroseconds + maxSlice.inMicroseconds;
    try {
      final result = action();
      if (_interrupted.contains(address)) throw const VeneraException('来源同步脚本执行超时');
      return result;
    } finally {
      _deadlines.remove(address);
      _interrupted.remove(address);
    }
  }

  @override
  JsEvalResult evaluate(String command, {String? name, int? evalFlags, String? sourceUrl}) =>
      _slice(() => super.evaluate(command, name: name, evalFlags: evalFlags, sourceUrl: sourceUrl));

  @override
  int executePendingJob() => _slice(super.executePendingJob);

  @override
  void dispose() {
    final pointer = _pointer;
    try {
      super.dispose();
    } finally {
      if (pointer != null) {
        _deadlines.remove(pointer.address);
        _interrupted.remove(pointer.address);
        qjs.runtimeOpaques.remove(pointer);
        _pointer = null;
      }
    }
  }
}

JavascriptRuntime createBoundedVeneraRuntime() {
  // Windows' bundled DLL lacks JS_SetInterruptHandler; iOS uses JavaScriptCore.
  // Their UI remains isolated by the outer watchdog, but native interruption
  // is not claimed. Android/Linux fail closed rather than silently disabling
  // the verified native resource limits.
  if (!Platform.isAndroid && !Platform.isLinux) return getJavascriptRuntime(xhr: false);
  final lib = DynamicLibrary.open(Platform.isAndroid ? 'libfastdev_quickjs_runtime.so' :
      (Platform.environment['FLUTTER_TEST'] == 'true' ? Platform.environment['LIBQUICKJSC_TEST_PATH'] : Platform.environment['LIBQUICKJSC_PATH']) ?? 'libquickjs_c_bridge_plugin.so');
  final setMemoryLimit = lib.lookupFunction<_NativeSetMemoryLimit, _SetMemoryLimit>('JS_SetMemoryLimit');
  final setInterrupt = lib.lookupFunction<_NativeSetInterrupt, _SetInterrupt>('JS_SetInterruptHandler');
  final existing = Map<Pointer<qjs.JSRuntime>, Object?>.from(qjs.runtimeOpaques);
  final runtime = _GuardedRuntime();
  try {
    final pointer = qjs.runtimeOpaques.entries.where((e) => !identical(existing[e.key], e.value)).single.key;
    runtime._pointer = pointer;
    setMemoryLimit(pointer, _GuardedRuntime.maxMemoryBytes);
    setInterrupt(pointer, Pointer.fromFunction<_NativeInterrupt>(_interrupt, 1), nullptr);
    runtime.enableHandlePromises();
    return runtime;
  } catch (_) {
    runtime.dispose();
    rethrow;
  }
}
