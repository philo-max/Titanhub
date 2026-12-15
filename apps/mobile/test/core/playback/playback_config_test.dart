import 'package:flutter_test/flutter_test.dart';
import 'package:titanhub/core/playback/mpv_tuning.dart';
import 'package:titanhub/core/playback/playback_config.dart';
import 'package:titanhub/core/playback/video_renderer.dart';

void main() {
  group('LocalPlaybackConfig', () {
    test('默认值与序列化往返保持一致', () {
      const cfg = LocalPlaybackConfig.defaults;
      final restored = LocalPlaybackConfig.fromJsonString(cfg.toJsonString());
      expect(restored, cfg);
    });

    test('越界参数被收敛到安全区间，非法 JSON 回落默认值', () {
      final clamped = LocalPlaybackConfig.fromJson({
        'demuxerMaxBytes': 1,
        'demuxerMaxBackBytes': 999999999,
        'cacheSecs': 9999,
        'decoderFallbackEnabled': 'false',
        'doubleTapSeekSeconds': 1,
        'autoSkipCreditsSeconds': 500,
        'subAssForceMargins': false,
        'subFontFallback': '   ',
      });
      expect(clamped.demuxerMaxBytes, LocalPlaybackConfig.minDemuxerBytes);
      expect(clamped.demuxerMaxBackBytes, LocalPlaybackConfig.maxBackBufferBytes);
      expect(clamped.cacheSecs, LocalPlaybackConfig.maxCacheSecs);
      expect(clamped.decoderFallbackEnabled, isFalse);
      expect(clamped.doubleTapSeekSeconds, LocalPlaybackConfig.minDoubleTapSeekSeconds);
      expect(clamped.autoSkipCreditsSeconds, LocalPlaybackConfig.maxAutoSkipCreditsSeconds);
      expect(clamped.subAssForceMargins, isFalse);
      expect(clamped.subFontFallback, 'sans-serif');

      expect(LocalPlaybackConfig.fromJsonString('not-json'), LocalPlaybackConfig.defaults);
    });
  });

  group('buildMpvTuningProperties & applyMpvTuningProperties', () {
    test('默认生成网络重连、hwdec=auto-safe 与 ASS 字幕兜底属性', () {
      final props = buildMpvTuningProperties();
      expect(props['hwdec'], 'auto-safe');
      expect(props['sub-auto'], 'fuzzy');
      expect(props['sub-ass-force-margins'], 'yes');
      expect(props['sub-font'], 'sans-serif');
      expect(props['cache-secs'], '120');
    });

    test('关闭解码回落时不写入 hwdec 并应用自定义字幕字体', () async {
      final cfg = LocalPlaybackConfig.defaults.copyWith(
        decoderFallbackEnabled: false,
        subAssForceMargins: false,
        subFontFallback: 'Noto Sans CJK SC',
      );
      final applied = <String, String>{};
      await applyMpvTuningProperties(
        (k, v) async => applied[k] = v,
        config: cfg,
      );
      expect(applied.containsKey('hwdec'), isFalse);
      expect(applied['sub-ass-force-margins'], 'no');
      expect(applied['sub-font'], 'Noto Sans CJK SC');
    });
  });

  group('isHardwareDecoderFailureLog', () {
    test('识别 MediaCodec / HEVC Profile 8 / Dolby Vision 硬解失败日志', () {
      expect(
        isHardwareDecoderFailureLog(
          prefix: 'vd',
          text: 'Failed to initialize hardware decoder for hevc',
        ),
        isTrue,
      );
      expect(
        isHardwareDecoderFailureLog(
          prefix: 'ffmpeg',
          text: 'Unrecognized profile 8 for video/hevc',
        ),
        isTrue,
      );
      expect(
        isHardwareDecoderFailureLog(
          prefix: 'vo/gpu',
          text: 'Unsupported mime video/dolby-vision',
        ),
        isTrue,
      );
      expect(
        isHardwareDecoderFailureLog(
          prefix: 'ao',
          text: 'Failed to initialize hardware decoder',
        ),
        isFalse,
      );
    });
  });
}
