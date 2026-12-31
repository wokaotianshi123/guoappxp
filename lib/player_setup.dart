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
///
/// [display-fps-override] 固定 60Hz 输出目标，120/144Hz 屏幕也只插值到 60 帧。
/// [video-timing-offset] 必须恢复 mpv 默认的 0.05s：Windows 视频输出为了低延迟
/// 把它设成 0，在 display-resample 下渲染线程没有提前量，画面追不上显示节奏，
/// 声音却按 60Hz 时钟走，会出现音画不同步。
const interpolationMpvProperties = <String, String>{
  'video-sync': 'display-resample',
  'interpolation': 'yes',
  'tscale': 'oversample',
  'display-fps-override': '60',
  'video-timing-offset': '0.05',
};

/// 60 帧补帧关闭时逐项复位，避免残留上一次的显示同步模式。
const interpolationResetMpvProperties = <String, String>{
  'video-sync': 'audio',
  'interpolation': 'no',
  'tscale': 'oversample',
  'display-fps-override': '0',
  'video-timing-offset': '0.05',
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
///
/// [interpolate] 为 false 时不下发 60 帧补帧：待机预开的播放器只是静音停在
/// 首帧，不参与插值渲染，省下多台播放器同时插值带来的显存/GPU 压力和闪退。
Future<void> applyMpvPlaybackSettings(
  Player target,
  PlaybackPreferences preferences, {
  Map<String, String> extra = const {},
  bool interpolate = true,
}) async {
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
  final properties = <String, String>{
    if (hwdec != null) 'hwdec': hwdec,
    if (Platform.isAndroid) ...{
      'hwdec-codecs': 'all',
      'vd-lavc-skiploopfilter': 'nonkey',
      'vd-lavc-threads': '4',
      'vd-lavc-fast': 'yes',
      'framedrop': 'vo',
      'glsl-shaders': '',
    },
    ...(interpolate && preferences.effectiveFrameInterpolation
        ? interpolationMpvProperties
        : interpolationResetMpvProperties),
    ...(preferences.qualityEnhance
        ? qualityEnhanceMpvProperties
        : qualityEnhanceResetMpvProperties),
    'volume-max': '${volumeCap(boost: preferences.volumeBoost).round()}',
    'cache-pause-initial': 'no',
    'cache-pause-wait': '0.15',
    'network-timeout': '20',
    if (Platform.isLinux) 'audio-stream-silence': 'yes',
    ...extra,
  };
  await Future.wait([
    for (final entry in properties.entries)
      platform.setProperty(entry.key, entry.value),
  ]);
}
