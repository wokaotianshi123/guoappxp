import 'dart:io';

import 'package:media_kit/media_kit.dart';

import 'playback_preferences.dart';

/// 点播和直播共用的播放器构造 / 解码配置。
///
/// 两个入口如果各写一套 hwdec，会出现“点播软解、直播硬解”这种不一致；
/// 所以 60 帧、硬解方式、画质增强、音量增强和 Android 兼容参数都收在这里。
/// 直播入口只创建一台 mpv，但仍然调用同一个 [applyMpvPlaybackSettings]。
Player createMpvPlayer() => Player(
  configuration: const PlayerConfiguration(
    bufferSize: 32 * 1024 * 1024,
    logLevel: MPVLogLevel.error,
  ),
);

/// 60 帧补帧开启时写入的 mpv 参数（display-resample + 帧插值）。
const interpolationMpvProperties = <String, String>{
  'video-sync': 'display-resample',
  'interpolation': 'yes',
  'tscale': 'oversample',
  'display-fps-override': '60',
};

/// 60 帧补帧关闭时逐项复位，避免残留上一次的显示同步模式。
const interpolationResetMpvProperties = <String, String>{
  'video-sync': 'audio',
  'interpolation': 'no',
  'tscale': 'oversample',
  'display-fps-override': '0',
};

/// 画质增强开启时写的全部 mpv 参数。
const qualityEnhanceMpvProperties = <String, String>{
  'scale': 'lanczos',
  'cscale': 'lanczos',
  'dscale': 'mitchell',
  'sigmoid-upscaling': 'yes',
  'correct-downscaling': 'yes',
  'deband': 'yes',
  'deband-iterations': '2',
  'deband-threshold': '48',
  'sharpen': '0.4',
};

/// 画质增强关闭时逐项复位到 mpv 默认，与开启表同键集。
const qualityEnhanceResetMpvProperties = <String, String>{
  'scale': 'bilinear',
  'cscale': 'bilinear',
  'dscale': 'bilinear',
  'sigmoid-upscaling': 'no',
  'correct-downscaling': 'yes',
  'deband': 'no',
  'deband-iterations': '1',
  'deband-threshold': '48',
  'sharpen': '0',
};

/// 把「设置 › 播放」中的解码方式、Android mpv 兼容参数、
/// 60 帧补帧、画质增强与音量增强下发到 mpv。
/// 点播与直播都走这个函数，避免直播永远停在 mpv 默认值上。
Future<void> applyMpvPlaybackSettings(
  Player target,
  PlaybackPreferences preferences,
) async {
  final platform = target.platform;
  if (platform is! NativePlayer) return;
  final decoder = preferences.televisionDecoder;
  final hwdec = switch (decoder) {
    TelevisionDecoder.software => 'no',
    TelevisionDecoder.hardwareDirect when Platform.isAndroid => 'mediacodec',
    TelevisionDecoder.hardware when Platform.isAndroid => 'mediacodec-copy',
    TelevisionDecoder.hardware when Platform.isIOS || Platform.isMacOS =>
      'videotoolbox-copy',
    TelevisionDecoder.hardware when Platform.isLinux => 'auto-copy',
    TelevisionDecoder.optimized || TelevisionDecoder.hardwareDirect
        when Platform.isIOS =>
      'videotoolbox,videotoolbox-copy',
    TelevisionDecoder.optimized || TelevisionDecoder.hardwareDirect
        when Platform.isWindows =>
      'd3d11va',
    _ when Platform.isIOS => 'videotoolbox-copy',
    _ when Platform.isWindows => 'd3d11va',
    _ when Platform.isAndroid => 'auto-safe',
    _ when Platform.isMacOS => 'auto-safe',
    _ when Platform.isLinux => 'auto-safe',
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
  // 开/关都整表写：关时逐项复位到 mpv 默认，不留上一集
  // 或上次开启的缩放/tscale/display-fps 残留。
  final interpolationProperties = preferences.effectiveFrameInterpolation
      ? interpolationMpvProperties
      : interpolationResetMpvProperties;
  for (final property in interpolationProperties.entries) {
    await platform.setProperty(property.key, property.value);
  }
  final enhanceProperties = preferences.qualityEnhance
      ? qualityEnhanceMpvProperties
      : qualityEnhanceResetMpvProperties;
  for (final property in enhanceProperties.entries) {
    await platform.setProperty(property.key, property.value);
  }
  // 音量增强：开启时把 mpv volume-max 提到 200（约 +6dB），关闭复位到 100。
  await platform.setProperty(
    'volume-max',
    '${volumeCap(boost: preferences.volumeBoost).round()}',
  );
  // 起播参数：不等初始缓存攒满就出画，弱网下靠换线兜底。
  await platform.setProperty('cache-pause-initial', 'no');
  await platform.setProperty('cache-pause-wait', '0.5');
  await platform.setProperty('network-timeout', '20');
  if (Platform.isLinux) {
    await platform.setProperty('audio-stream-silence', 'yes');
  }
}
