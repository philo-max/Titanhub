import 'dart:convert';

/// 本地优先的播放器与字幕配置（零服务端依赖，支持 JSON 导入导出与范围收敛）。
///
/// 借鉴主流商业流媒体客户端的配置驱动设计，但完全由本地默认值与用户配置驱动。
class LocalPlaybackConfig {
  static const int minDemuxerBytes = 32 * 1024 * 1024;
  static const int maxDemuxerBytes = 512 * 1024 * 1024;
  static const int minBackBufferBytes = 8 * 1024 * 1024;
  static const int maxBackBufferBytes = 128 * 1024 * 1024;
  static const int minCacheSecs = 15;
  static const int maxCacheSecs = 600;
  static const int minDoubleTapSeekSeconds = 5;
  static const int maxDoubleTapSeekSeconds = 30;
  static const int maxAutoSkipCreditsSeconds = 180;

  final int demuxerMaxBytes;
  final int demuxerMaxBackBytes;
  final int cacheSecs;
  final bool decoderFallbackEnabled;
  final int doubleTapSeekSeconds;
  final int autoSkipCreditsSeconds;
  final bool subAssForceMargins;
  final String subFontFallback;

  const LocalPlaybackConfig({
    this.demuxerMaxBytes = 150 * 1024 * 1024,
    this.demuxerMaxBackBytes = 32 * 1024 * 1024,
    this.cacheSecs = 120,
    this.decoderFallbackEnabled = true,
    this.doubleTapSeekSeconds = 10,
    this.autoSkipCreditsSeconds = 0,
    this.subAssForceMargins = true,
    this.subFontFallback = 'sans-serif',
  });

  static const LocalPlaybackConfig defaults = LocalPlaybackConfig();

  /// 对外部导入或用户输入的任意 JSON 做安全范围收敛，避免非法值导致播放器异常。
  factory LocalPlaybackConfig.fromJson(Map<String, dynamic> json) {
    int clampInt(Object? raw, int fallback, int min, int max) {
      final parsed = raw is num ? raw.toInt() : int.tryParse('$raw');
      if (parsed == null) return fallback;
      if (parsed < min) return min;
      if (parsed > max) return max;
      return parsed;
    }

    bool parseBool(Object? raw, bool fallback) {
      if (raw is bool) return raw;
      if (raw is String) {
        if (raw.toLowerCase() == 'true') return true;
        if (raw.toLowerCase() == 'false') return false;
      }
      return fallback;
    }

    final rawFont = json['subFontFallback'];
    final font = (rawFont is String && rawFont.trim().isNotEmpty)
        ? rawFont.trim()
        : defaults.subFontFallback;

    return LocalPlaybackConfig(
      demuxerMaxBytes: clampInt(
        json['demuxerMaxBytes'],
        defaults.demuxerMaxBytes,
        minDemuxerBytes,
        maxDemuxerBytes,
      ),
      demuxerMaxBackBytes: clampInt(
        json['demuxerMaxBackBytes'],
        defaults.demuxerMaxBackBytes,
        minBackBufferBytes,
        maxBackBufferBytes,
      ),
      cacheSecs: clampInt(
        json['cacheSecs'],
        defaults.cacheSecs,
        minCacheSecs,
        maxCacheSecs,
      ),
      decoderFallbackEnabled: parseBool(
        json['decoderFallbackEnabled'],
        defaults.decoderFallbackEnabled,
      ),
      doubleTapSeekSeconds: clampInt(
        json['doubleTapSeekSeconds'],
        defaults.doubleTapSeekSeconds,
        minDoubleTapSeekSeconds,
        maxDoubleTapSeekSeconds,
      ),
      autoSkipCreditsSeconds: clampInt(
        json['autoSkipCreditsSeconds'],
        defaults.autoSkipCreditsSeconds,
        0,
        maxAutoSkipCreditsSeconds,
      ),
      subAssForceMargins: parseBool(
        json['subAssForceMargins'],
        defaults.subAssForceMargins,
      ),
      subFontFallback: font,
    );
  }

  factory LocalPlaybackConfig.fromJsonString(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return LocalPlaybackConfig.fromJson(decoded);
      }
    } catch (_) {
      // 无效配置静默回退到安全默认值
    }
    return defaults;
  }

  Map<String, dynamic> toJson() => {
        'demuxerMaxBytes': demuxerMaxBytes,
        'demuxerMaxBackBytes': demuxerMaxBackBytes,
        'cacheSecs': cacheSecs,
        'decoderFallbackEnabled': decoderFallbackEnabled,
        'doubleTapSeekSeconds': doubleTapSeekSeconds,
        'autoSkipCreditsSeconds': autoSkipCreditsSeconds,
        'subAssForceMargins': subAssForceMargins,
        'subFontFallback': subFontFallback,
      };

  String toJsonString() => jsonEncode(toJson());

  LocalPlaybackConfig copyWith({
    int? demuxerMaxBytes,
    int? demuxerMaxBackBytes,
    int? cacheSecs,
    bool? decoderFallbackEnabled,
    int? doubleTapSeekSeconds,
    int? autoSkipCreditsSeconds,
    bool? subAssForceMargins,
    String? subFontFallback,
  }) {
    return LocalPlaybackConfig.fromJson({
      'demuxerMaxBytes': demuxerMaxBytes ?? this.demuxerMaxBytes,
      'demuxerMaxBackBytes': demuxerMaxBackBytes ?? this.demuxerMaxBackBytes,
      'cacheSecs': cacheSecs ?? this.cacheSecs,
      'decoderFallbackEnabled': decoderFallbackEnabled ?? this.decoderFallbackEnabled,
      'doubleTapSeekSeconds': doubleTapSeekSeconds ?? this.doubleTapSeekSeconds,
      'autoSkipCreditsSeconds': autoSkipCreditsSeconds ?? this.autoSkipCreditsSeconds,
      'subAssForceMargins': subAssForceMargins ?? this.subAssForceMargins,
      'subFontFallback': subFontFallback ?? this.subFontFallback,
    });
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalPlaybackConfig &&
          demuxerMaxBytes == other.demuxerMaxBytes &&
          demuxerMaxBackBytes == other.demuxerMaxBackBytes &&
          cacheSecs == other.cacheSecs &&
          decoderFallbackEnabled == other.decoderFallbackEnabled &&
          doubleTapSeekSeconds == other.doubleTapSeekSeconds &&
          autoSkipCreditsSeconds == other.autoSkipCreditsSeconds &&
          subAssForceMargins == other.subAssForceMargins &&
          subFontFallback == other.subFontFallback;

  @override
  int get hashCode => Object.hash(
        demuxerMaxBytes,
        demuxerMaxBackBytes,
        cacheSecs,
        decoderFallbackEnabled,
        doubleTapSeekSeconds,
        autoSkipCreditsSeconds,
        subAssForceMargins,
        subFontFallback,
      );
}
