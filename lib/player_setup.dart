import 'dart:io';

import 'package:media_kit/media_kit.dart';

import 'android_exo_player.dart';
import 'playback_preferences.dart';

/// 点播和直播共用的播放器构造 / 解码配置。
///
/// 两个入口如果各写一套 hwdec，会出现“点播软解、直播硬解”这种不一致；
/// 所以 60 帧、硬解方式和 Android 兼容参数都收在这里。直播入口只创建一台
/// mpv，但仍然调用同一个 [applyMpvPlaybackSettings]。
Player createMpvPlayer() => Player(
  configuration: const PlayerConfiguration(
    bufferSize: 32 * 1024 * 1024,
    logLevel: MPVLogLevel.error,
  ),
);

/// Android ExoPlayer 内核；[software] 与点播的「解码方式」保持同一份来源。
Player createExoPlayer({required bool software, required bool lowMemory}) {
  const configuration = PlayerConfiguration();
  return Player(
    configuration: configuration,
    platformPlayer: AndroidExoPlayer(
      configuration: configuration,
      software: software,
      lowMemory: lowMemory,
    ),
  );
}

/// 把「设置 › 播放」中的解码方式、Android mpv 兼容参数和 60 帧补帧
/// 下发到 mpv。点播与直播都走这个函数，避免直播永远停在 mpv 默认值上。
Future<void> applyMpvPlaybackSettings(
  Player target,
  PlaybackPreferences preferences,
) async {
  final platform = target.platform;
  if (platform is! NativePlayer) return;
  final decoder = preferences.televisionDecoder;
  final hwdec = switch (decoder) {
    TelevisionDecoder.software => 'no',
    TelevisionDecoder.hardware when Platform.isAndroid => 'mediacodec-copy',
    TelevisionDecoder.hardware when Platform.isIOS || Platform.isMacOS =>
      'videotoolbox-copy',
    _ when Platform.isWindows => 'd3d11va',
    _ when Platform.isAndroid => 'auto-safe',
    _ when Platform.isMacOS => 'auto-safe',
    _ => null,
  };
  if (hwdec != null) await platform.setProperty('hwdec', hwdec);
  if (Platform.isAndroid) {
    await platform.setProperty('hwdec-codecs', 'all');
    await platform.setProperty('vd-lavc-skiploopfilter', 'nonkey');
    await platform.setProperty('vd-lavc-threads', '4');
    await platform.setProperty('vd-lavc-fast', 'yes');
    await platform.setProperty('framedrop', 'vo');
    // 「硬解（修正偏蓝）」已移除，不再挂色度交换着色器（#144、#240、#244）。
    await platform.setProperty('glsl-shaders', '');
  }
  // 60 帧补帧来自糖果的开关：让 mpv 按 60fps 显示节奏做帧插值。
  // 关掉时显式回到音频同步，避免上次用完留在 display-resample。
  if (preferences.frameInterpolation) {
    await platform.setProperty('video-sync', 'display-resample');
    await platform.setProperty('interpolation', 'yes');
    await platform.setProperty('tscale', 'oversample');
    await platform.setProperty('display-fps-override', '60');
  } else {
    await platform.setProperty('video-sync', 'audio');
    await platform.setProperty('interpolation', 'no');
    await platform.setProperty('display-fps-override', '0');
  }
}
