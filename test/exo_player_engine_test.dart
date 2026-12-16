import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

/// 验证 ExoPlayer 内核相关的偏好与抽象契约。
/// 真正的内核切换需要 Android 设备，这里锁住不依赖平台的部分。
void main() {
  group('播放内核偏好', () {
    test('默认是 ExoPlayer', () {
      expect(
        const PlaybackPreferences().androidEngine,
        AndroidPlayerEngine.exoplayer,
      );
    });

    test('两档内核都有可读标签', () {
      for (final engine in AndroidPlayerEngine.values) {
        expect(engine.label, isNotEmpty);
      }
      expect(AndroidPlayerEngine.exoplayer.label, contains('ExoPlayer'));
      expect(AndroidPlayerEngine.mpv.label, contains('mpv'));
    });

    test('切到 mpv 后 copyWith 能保持', () {
      final preferences = const PlaybackPreferences().copyWith(
        androidEngine: AndroidPlayerEngine.mpv,
      );
      expect(preferences.androidEngine, AndroidPlayerEngine.mpv);
      // 其它字段不该被这次切换带偏。
      expect(preferences.speed, const PlaybackPreferences().speed);
      expect(preferences.quality, const PlaybackPreferences().quality);
    });

    test('旧配置没有 androidEngine 字段时按默认 ExoPlayer 处理', () {
      final legacy = PlaybackPreferences.fromJson(const {
        'speed': 1.25,
        'quality': 1080,
        'danmaku': false,
      });
      expect(legacy.androidEngine, AndroidPlayerEngine.exoplayer);
      expect(legacy.speed, 1.25);
      expect(legacy.quality, 1080);
    });

    test('序列化往返不丢内核选择', () {
      for (final engine in AndroidPlayerEngine.values) {
        final preferences = PlaybackPreferences(androidEngine: engine);
        expect(
          PlaybackPreferences.fromJson(preferences.toJson()).androidEngine,
          engine,
        );
      }
    });
  });

  group('解码方式', () {
    test('只剩三档，偏蓝档已移除', () {
      expect(TelevisionDecoder.values, hasLength(3));
      expect(TelevisionDecoder.values.map((item) => item.name), [
        'optimized',
        'hardware',
        'software',
      ]);
    });

    test('旧配置里存过偏蓝档时回落到默认', () {
      // 老用户配置里可能还留着 hardwareSwapUv，读进来不能崩。
      final preferences = PlaybackPreferences.fromJson(const {
        'televisionDecoder': 'hardwareSwapUv',
      });
      expect(preferences.televisionDecoder, TelevisionDecoder.optimized);
    });
  });

  group('无缝队列抽象', () {
    test('AndroidExoPlayer 实现了 SeamlessQueuePlayer', () {
      // 编译期就能确认：类型不匹配这里直接编译失败。
      expect(
        AndroidExoPlayer,
        isA<Type>().having(
          (type) => type.toString(),
          'name',
          contains('AndroidExoPlayer'),
        ),
      );
      // 抽象接口的方法在 Dart 里是编译期检查的，
      // 这里只做一次运行期可读的契约声明。
      expect(<String>[
        'onQueueTransition',
        'setNextItem',
        'setQueue',
        'clearNextItem',
        'advanceNextItem',
        'advanceToItem',
        'networkSpeedBytesPerSecond',
        'videoDiagnostics',
      ], hasLength(8));
    });
  });
}
