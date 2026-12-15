import 'dart:async';

import 'package:flutter/foundation.dart';

import 'playback_config.dart';

const int mpvDemuxerBufferBytes = 150 * 1024 * 1024;
const int _mpvDemuxerBackBufferBytes = 32 * 1024 * 1024;
const Duration _mpvPropertyTimeout = Duration(seconds: 10);

const Map<String, String> mpvNetworkProperties = {
  'demuxer-max-back-bytes': '$_mpvDemuxerBackBufferBytes',
  'cache-secs': '120',
  'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
};

/// 根据本地播放器配置构建完整 mpv 属性表（网络重连 + 解码回落 + ASS 字幕兼容兜底）。
Map<String, String> buildMpvTuningProperties([
  LocalPlaybackConfig config = LocalPlaybackConfig.defaults,
]) {
  return {
    'demuxer-max-back-bytes': '${config.demuxerMaxBackBytes}',
    'cache-secs': '${config.cacheSecs}',
    'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
    if (config.decoderFallbackEnabled) 'hwdec': 'auto-safe',
    'sub-auto': 'fuzzy',
    'sub-ass-force-margins': config.subAssForceMargins ? 'yes' : 'no',
    'sub-font': config.subFontFallback,
  };
}

void _logMpvPropertyFailure(String property, Object error) {
  debugPrint('mpv 属性 $property 设置失败：$error');
}

Future<void> applyMpvNetworkProperties(
  Future<void> Function(String property, String value) setProperty, {
  Duration perPropertyTimeout = _mpvPropertyTimeout,
  void Function(String property, Object error) onError = _logMpvPropertyFailure,
}) async {
  for (final entry in mpvNetworkProperties.entries) {
    try {
      await setProperty(entry.key, entry.value).timeout(perPropertyTimeout);
    } catch (error) {
      onError(entry.key, error);
    }
  }
}

/// 逐项应用本地配置生成的 mpv 调优属性，单项超时或不支持时吞错并记录，不阻塞起播。
Future<void> applyMpvTuningProperties(
  Future<void> Function(String property, String value) setProperty, {
  LocalPlaybackConfig config = LocalPlaybackConfig.defaults,
  Duration perPropertyTimeout = _mpvPropertyTimeout,
  void Function(String property, Object error) onError = _logMpvPropertyFailure,
}) async {
  final props = buildMpvTuningProperties(config);
  for (final entry in props.entries) {
    try {
      await setProperty(entry.key, entry.value).timeout(perPropertyTimeout);
    } catch (error) {
      onError(entry.key, error);
    }
  }
}
