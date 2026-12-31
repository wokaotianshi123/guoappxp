import 'dart:math' as math;
import 'dart:ui' show Size;

import 'catalog_sort.dart';
import 'desktop_player_bindings.dart';
import 'playback_skip.dart' show clampSkipSeconds;

const playbackSpeeds = [.5, .75, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 3.0];

/// 自定义倍速范围与步进（滑杆/±钮/遥控左右键共用）：
/// 0.01 微调（如 1.03），常规档位见 [playbackSpeeds]。
const customSpeedMin = .25;
const customSpeedMax = 4.0;
const customSpeedStep = .01;

double clampCustomSpeed(double value) => value.isNaN
    ? 1.0
    : ((value.clamp(customSpeedMin, customSpeedMax) * 100).round() / 100)
          .toDouble();

String speedLabel(double speed) =>
    '${speed == speed.roundToDouble() ? speed.toInt() : speed}x';

/// [ ] 快捷键步进倍速：沿常规档位上下一档；当前是自定义
/// 倍速（如 1.03）时跳到相邻档位（] 到 1.1、[ 到 1.0），
/// 到头停在首尾档不回绕。
double steppedPlaybackSpeed(double current, {required bool up}) {
  if (up) {
    for (final speed in playbackSpeeds) {
      if (speed > current + 0.001) return speed;
    }
    return playbackSpeeds.last;
  }
  for (final speed in playbackSpeeds.reversed) {
    if (speed < current - 0.001) return speed;
  }
  return playbackSpeeds.first;
}

// 兼容旧调用方（细粒度倍速滑块等）使用的别名。
const minPlaybackSpeed = customSpeedMin;
const maxPlaybackSpeed = customSpeedMax;
const playbackStepsPerUnit = 100;
double snapPlaybackSpeed(double speed) => clampCustomSpeed(speed);

const boostSpeeds = [1.5, 2.0, 2.5, 3.0, 4.0];
const danmakuColors = [
  0xFFFFFFFF,
  0xFFFFE066,
  0xFF66E0FF,
  0xFFFF8FB8,
  0xFF8CF08C,
];

enum AndroidPlayerEngine { exoplayer, mpv }

/// 播放失败时怎么办（设置 › 播放偏好 › 播放失败时）：
/// auto 先换本剧其他线路、仍失败再换其他站点的同名剧同集续播；
/// line 只换线；source 只换站；off 不自动换，停下来报错。
enum PlaybackFailureMode {
  auto('自动'),
  line('自动换线'),
  source('自动换站'),
  off('关闭');

  const PlaybackFailureMode(this.label);
  final String label;

  bool get triesLine => this == auto || this == line;
  bool get triesSource => this == auto || this == source;
}

enum TelevisionDecoder { optimized, hardware, software, hardwareDirect }

enum DanmakuCoverage {
  quarter(.25, '顶部四分之一'),
  half(.5, '顶部一半'),
  full(1, '全部');

  const DanmakuCoverage(this.fraction, this.label);
  final double fraction;
  final String label;
}

enum DanmakuMerge {
  off(0, '关闭'),
  ten(10, '10 秒'),
  twenty(20, '20 秒'),
  thirty(30, '30 秒');

  const DanmakuMerge(this.seconds, this.label);
  final int seconds;
  final String label;
}

enum PlaybackEngine {
  native('原生'),
  compat('兼容（iDuanJu 管线）');

  const PlaybackEngine(this.label);
  final String label;
}

enum VideoFit {
  auto('自动'),
  stretch('拉伸'),
  crop('裁切'),
  fitWidth('等宽'),
  fitHeight('等高'),
  original('原始'),
  ratio4x3('4:3'),
  ratio16x9('16:9');

  const VideoFit(this.label);
  final String label;

  Size size(Size box, Size video, double pixelRatio) {
    final aspect = video.width / video.height;
    double long(double ratio) => aspect < 1 ? 1 / ratio : ratio;
    Size fit(double aspect, double Function(double, double) pick) {
      final height = pick(box.height, box.width / aspect);
      return Size(height * aspect, height);
    }

    return switch (this) {
      auto => fit(aspect, math.min),
      stretch => box,
      crop => fit(aspect, math.max),
      fitWidth => Size(box.width, box.width / aspect),
      fitHeight => Size(box.height * aspect, box.height),
      original => video / pixelRatio,
      ratio4x3 => fit(long(4 / 3), math.min),
      ratio16x9 => fit(long(16 / 9), math.min),
    };
  }
}

const danmakuScaleMin = .6;
const danmakuScaleMax = 2.0;

const danmakuStrokeMin = 0.0;
const danmakuStrokeMax = 6.0;

const danmakuShadowMin = 0.0;
const danmakuShadowMax = 12.0;

const danmakuSpeedMin = .5;
const danmakuSpeedMax = 2.0;

const danmakuWordLength = 40;
const danmakuWordLimit = 60;

/// 音量增强开启后的上限（200 约 +6dB）；关闭时上限为 100。
const volumeBoostMax = 200.0;

double volumeCap({required bool boost}) => boost ? volumeBoostMax : 100.0;

double clampVolume(double value, {required bool boost}) =>
    value.isFinite ? value.clamp(0.0, volumeCap(boost: boost)) : 0.0;

class PlaybackPreferences {
  const PlaybackPreferences({
    this.speed = 1,
    this.boostSpeed = 2,
    this.quality = 0,
    this.autoAdvance = true,
    this.reserveRecommend = true,
    this.failureMode = PlaybackFailureMode.auto,
    this.danmaku = true,
    this.danmakuScale = 1,
    this.danmakuColor = 0xFFFFFFFF,
    this.danmakuOpacity = 1,
    this.danmakuBold = true,
    this.danmakuStroke = 0,
    this.danmakuShadow = 3,
    this.danmakuCoverage = DanmakuCoverage.half,
    this.danmakuSpeed = 1,
    this.danmakuMerge = DanmakuMerge.ten,
    this.danmakuWords = const [],
    this.danmakuBlockEnabled = true,
    this.preload = true,
    this.androidEngine = AndroidPlayerEngine.exoplayer,
    this.televisionDecoder = TelevisionDecoder.optimized,
    this.playbackEngine = PlaybackEngine.compat,
    this.preopen,
    this.doubleTapSeek = true,
    this.swipeLevels = true,
    this.swipeEpisodes = false,
    this.progressLine = true,
    this.showClock = true,
    this.showNetworkSpeed = true,
    this.autoHideControls = true,
    this.hideSystemBars = true,
    this.portraitStyleForWide = false,
    this.directPlay = false,
    this.autoPictureInPicture = false,
    this.backgroundPlayback = false,
    this.keepPlayingOnExit = false,
    this.listenMode = false,
    this.skipIntroSeconds = 0,
    this.skipOutroSeconds = 0,
    this.volumeBoost = false,
    this.videoFit = VideoFit.auto,
    this.adBlock = true,
    this.frameInterpolation = false,
    this.frameInterpolation60 = false,
    this.qualityEnhance = false,
    this.desktopBindings = const DesktopPlayerBindings(),
  });

  final double speed;
  final int quality;
  final bool autoAdvance;

  /// 看完自动推荐（无限流）：整部/整季看完后直接接着播同类同风格的剧；
  /// 关掉看完就停。存储键沿用 reserveRecommend，旧存档直接生效。
  final bool reserveRecommend;
  final PlaybackFailureMode failureMode;
  final bool danmaku;
  final double danmakuScale;
  final int danmakuColor;
  final double danmakuOpacity;
  final bool danmakuBold;
  final double danmakuStroke;
  final double danmakuShadow;
  final DanmakuCoverage danmakuCoverage;
  final double danmakuSpeed;
  final DanmakuMerge danmakuMerge;
  final double boostSpeed;

  String get boostLabel =>
      '${boostSpeed % 1 == 0 ? boostSpeed.toInt() : boostSpeed} 倍速';
  final List<String> danmakuWords;
  final bool danmakuBlockEnabled;
  final bool preload;
  final AndroidPlayerEngine androidEngine;
  final TelevisionDecoder televisionDecoder;
  final PlaybackEngine playbackEngine;

  final bool? preopen;
  final bool doubleTapSeek;
  final bool swipeLevels;
  final bool swipeEpisodes;
  final bool progressLine;
  final bool showClock;
  final bool showNetworkSpeed;
  final bool autoHideControls;
  final bool hideSystemBars;
  final bool portraitStyleForWide;
  final bool directPlay;
  final bool autoPictureInPicture;
  final bool backgroundPlayback;

  /// 退出播放页后继续播放：返回主界面时保留音频，并在底部显示迷你控制条。
  final bool keepPlayingOnExit;

  /// 听书模式总开关：兼容映射 guoappxp 旧版「后台播放」「退出播放页后继续播放」。
  final bool listenMode;

  /// 全局默认片头/片尾跳过秒数，0=关；播放页按剧记忆优先。
  final int skipIntroSeconds;
  final int skipOutroSeconds;
  final bool volumeBoost;

  final VideoFit videoFit;
  final bool adBlock;
  /// 60 帧补帧：mpv 的帧插值 / 显示同步，只在 mpv 内核生效。
  final bool frameInterpolation;
  /// 60 帧补帧（新键，兼容 [frameInterpolation]）。
  final bool frameInterpolation60;
  /// 画质增强（mpv 高质量缩放+去色带）。
  final bool qualityEnhance;
  final DesktopPlayerBindings desktopBindings;

  bool get effectiveBackgroundPlayback => backgroundPlayback || listenMode;
  bool get effectiveKeepPlayingOnExit => keepPlayingOnExit || listenMode;
  bool get effectiveFrameInterpolation =>
      frameInterpolation || frameInterpolation60;

  /// 设置里只保留「预加载接下来 5 集」；预开下一集/预开 3 集不再作为选项，
  /// 统一按平台默认（手机、平板、电脑预开，电视不预开）。旧的 preopen 存档
  /// 字段仍保留读写，仅用于兼容。
  bool preopens({required bool television}) => !television;

  PlaybackPreferences copyWith({
    double? speed,
    int? quality,
    bool? autoAdvance,
    bool? reserveRecommend,
    PlaybackFailureMode? failureMode,
    bool? danmaku,
    double? danmakuScale,
    int? danmakuColor,
    double? danmakuOpacity,
    bool? danmakuBold,
    double? danmakuStroke,
    double? danmakuShadow,
    DanmakuCoverage? danmakuCoverage,
    double? danmakuSpeed,
    DanmakuMerge? danmakuMerge,
    double? boostSpeed,
    List<String>? danmakuWords,
    bool? danmakuBlockEnabled,
    bool? preload,
    AndroidPlayerEngine? androidEngine,
    TelevisionDecoder? televisionDecoder,
    PlaybackEngine? playbackEngine,
    bool? preopen,
    bool? doubleTapSeek,
    bool? swipeLevels,
    bool? swipeEpisodes,
    bool? progressLine,
    bool? showClock,
    bool? showNetworkSpeed,
    bool? autoHideControls,
    bool? hideSystemBars,
    bool? portraitStyleForWide,
    bool? directPlay,
    bool? autoPictureInPicture,
    bool? backgroundPlayback,
    bool? keepPlayingOnExit,
    bool? listenMode,
    int? skipIntroSeconds,
    int? skipOutroSeconds,
    bool? volumeBoost,
    VideoFit? videoFit,
    bool? adBlock,
    bool? frameInterpolation,
    bool? frameInterpolation60,
    bool? qualityEnhance,
    DesktopPlayerBindings? desktopBindings,
  }) => PlaybackPreferences(
    speed: speed ?? this.speed,
    quality: quality ?? this.quality,
    autoAdvance: autoAdvance ?? this.autoAdvance,
    reserveRecommend: reserveRecommend ?? this.reserveRecommend,
    failureMode: failureMode ?? this.failureMode,
    danmaku: danmaku ?? this.danmaku,
    danmakuScale: danmakuScale ?? this.danmakuScale,
    danmakuColor: danmakuColor ?? this.danmakuColor,
    danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
    danmakuBold: danmakuBold ?? this.danmakuBold,
    danmakuStroke: danmakuStroke ?? this.danmakuStroke,
    danmakuShadow: danmakuShadow ?? this.danmakuShadow,
    danmakuCoverage: danmakuCoverage ?? this.danmakuCoverage,
    danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
    danmakuMerge: danmakuMerge ?? this.danmakuMerge,
    boostSpeed: boostSpeed ?? this.boostSpeed,
    danmakuWords: danmakuWords ?? this.danmakuWords,
    danmakuBlockEnabled: danmakuBlockEnabled ?? this.danmakuBlockEnabled,
    preload: preload ?? this.preload,
    androidEngine: androidEngine ?? this.androidEngine,
    televisionDecoder: televisionDecoder ?? this.televisionDecoder,
    playbackEngine: playbackEngine ?? this.playbackEngine,
    preopen: preopen ?? this.preopen,
    doubleTapSeek: doubleTapSeek ?? this.doubleTapSeek,
    swipeLevels: swipeLevels ?? this.swipeLevels,
    swipeEpisodes: swipeEpisodes ?? this.swipeEpisodes,
    progressLine: progressLine ?? this.progressLine,
    showClock: showClock ?? this.showClock,
    showNetworkSpeed: showNetworkSpeed ?? this.showNetworkSpeed,
    autoHideControls: autoHideControls ?? this.autoHideControls,
    hideSystemBars: hideSystemBars ?? this.hideSystemBars,
    portraitStyleForWide: portraitStyleForWide ?? this.portraitStyleForWide,
    directPlay: directPlay ?? this.directPlay,
    autoPictureInPicture: autoPictureInPicture ?? this.autoPictureInPicture,
    backgroundPlayback: backgroundPlayback ?? this.backgroundPlayback,
    keepPlayingOnExit: keepPlayingOnExit ?? this.keepPlayingOnExit,
    listenMode: listenMode ?? this.listenMode,
    skipIntroSeconds:
        skipIntroSeconds == null
            ? this.skipIntroSeconds
            : clampSkipSeconds(skipIntroSeconds),
    skipOutroSeconds:
        skipOutroSeconds == null
            ? this.skipOutroSeconds
            : clampSkipSeconds(skipOutroSeconds),
    volumeBoost: volumeBoost ?? this.volumeBoost,
    videoFit: videoFit ?? this.videoFit,
    adBlock: adBlock ?? this.adBlock,
    frameInterpolation: frameInterpolation ?? this.frameInterpolation,
    frameInterpolation60: frameInterpolation60 ?? this.frameInterpolation60,
    qualityEnhance: qualityEnhance ?? this.qualityEnhance,
    desktopBindings: desktopBindings ?? this.desktopBindings,
  );

  Map<String, dynamic> toJson() => {
    'speed': speed,
    'quality': quality,
    'autoAdvance': autoAdvance,
    if (!reserveRecommend) 'reserveRecommend': reserveRecommend,
    if (failureMode != PlaybackFailureMode.auto)
      'failureMode': failureMode.name,
    'danmaku': danmaku,
    'danmakuScale': danmakuScale,
    'danmakuColor': danmakuColor,
    'danmakuOpacity': danmakuOpacity,
    'danmakuBold': danmakuBold,
    'danmakuStroke': danmakuStroke,
    'danmakuShadow': danmakuShadow,
    'danmakuCoverage': danmakuCoverage.name,
    'danmakuSpeed': danmakuSpeed,
    'danmakuMerge': danmakuMerge.name,
    'boostSpeed': boostSpeed,
    'danmakuWords': danmakuWords,
    'danmakuBlockEnabled': danmakuBlockEnabled,
    'preload': preload,
    if (androidEngine != AndroidPlayerEngine.exoplayer)
      'androidEngine': androidEngine.name,
    'televisionDecoder': televisionDecoder.name,
    'playbackEngine': playbackEngine.name,
    if (preopen != null) 'preopen': preopen,
    'doubleTapSeek': doubleTapSeek,
    'swipeLevels': swipeLevels,
    'swipeEpisodes': swipeEpisodes,
    'progressLine': progressLine,
    'showClock': showClock,
    'showNetworkSpeed': showNetworkSpeed,
    'autoHideControls': autoHideControls,
    'hideSystemBars': hideSystemBars,
    'portraitStyleForWide': portraitStyleForWide,
    'directPlay': directPlay,
    'autoPictureInPicture': autoPictureInPicture,
    'backgroundPlayback': backgroundPlayback,
    'keepPlayingOnExit': keepPlayingOnExit,
    if (listenMode) 'listenMode': listenMode,
    if (skipIntroSeconds > 0) 'skipIntroSeconds': skipIntroSeconds,
    if (skipOutroSeconds > 0) 'skipOutroSeconds': skipOutroSeconds,
    if (volumeBoost) 'volumeBoost': volumeBoost,
    'videoFit': videoFit.name,
    'adBlock': adBlock,
    'frameInterpolation': frameInterpolation,
    if (frameInterpolation60) 'frameInterpolation60': frameInterpolation60,
    if (qualityEnhance) 'qualityEnhance': qualityEnhance,
    if (!desktopBindings.isDefault) 'desktopBindings': desktopBindings.toJson(),
  };

  factory PlaybackPreferences.fromJson(Map<String, dynamic> value) {
    // 逐字段容错：一个字段损坏只回退该字段默认，
    // 不让整表播放偏好被上层 catch 后全部重置。
    double numOr(String key, double fallback) {
      final raw = value[key];
      return raw is num && raw.isFinite ? raw.toDouble() : fallback;
    }

    bool boolOr(String key, bool fallback) =>
        value[key] is bool ? value[key] as bool : fallback;
    final speed = numOr('speed', 1);
    final qualityRaw = value['quality'];
    final quality = qualityRaw is num && qualityRaw.isFinite
        ? qualityRaw.toInt()
        : 0;
    final boostSpeed = numOr('boostSpeed', 2);
    final autoAdvance = boolOr('autoAdvance', true);
    final danmaku = boolOr('danmaku', true);
    final preload = boolOr('preload', true);
    final danmakuScale = numOr('danmakuScale', 1);
    final danmakuColor = value['danmakuColor'] is int
        ? value['danmakuColor'] as int
        : 0xFFFFFFFF;
    if (!speed.isFinite ||
        speed < customSpeedMin ||
        speed > customSpeedMax ||
        quality < 0 ||
        quality > 4320) {
      throw const FormatException('播放偏好无效');
    }
    final backgroundPlayback = boolOr('backgroundPlayback', false);
    final keepPlayingOnExit = boolOr('keepPlayingOnExit', false);
    final frameInterpolation = boolOr('frameInterpolation', false);
    return PlaybackPreferences(
      speed: clampCustomSpeed(speed),
      boostSpeed: boostSpeeds.contains(boostSpeed) ? boostSpeed : 2,
      quality: quality,
      autoAdvance: autoAdvance,
      reserveRecommend: boolOr('reserveRecommend', true),
      failureMode:
          PlaybackFailureMode.values.asNameMap()[value['failureMode']] ??
          PlaybackFailureMode.auto,
      danmaku: danmaku,
      danmakuScale: danmakuScale.clamp(danmakuScaleMin, danmakuScaleMax),
      danmakuColor: danmakuColors.contains(danmakuColor)
          ? danmakuColor
          : 0xFFFFFFFF,
      danmakuOpacity: numOr('danmakuOpacity', 1).clamp(0.1, 1.0),
      danmakuBold: boolOr('danmakuBold', true),
      danmakuStroke: numOr(
        'danmakuStroke',
        0,
      ).clamp(danmakuStrokeMin, danmakuStrokeMax),
      danmakuShadow: numOr(
        'danmakuShadow',
        3,
      ).clamp(danmakuShadowMin, danmakuShadowMax),
      danmakuCoverage:
          DanmakuCoverage.values.asNameMap()[value['danmakuCoverage']] ??
          DanmakuCoverage.half,
      danmakuSpeed: numOr(
        'danmakuSpeed',
        1,
      ).clamp(danmakuSpeedMin, danmakuSpeedMax),
      danmakuMerge:
          DanmakuMerge.values.asNameMap()[value['danmakuMerge']] ??
          DanmakuMerge.ten,
      danmakuWords: normalizeDanmakuWords(value['danmakuWords']),
      danmakuBlockEnabled: boolOr('danmakuBlockEnabled', true),
      preload: preload,
      androidEngine:
          AndroidPlayerEngine.values.asNameMap()[value['androidEngine']] ??
          AndroidPlayerEngine.exoplayer,
      televisionDecoder:
          TelevisionDecoder.values.asNameMap()[value['televisionDecoder']] ??
          TelevisionDecoder.optimized,
      playbackEngine:
          PlaybackEngine.values.asNameMap()[value['playbackEngine']] ??
          PlaybackEngine.compat,
      preopen: value['preopen'] is bool ? value['preopen'] as bool : null,
      doubleTapSeek: boolOr('doubleTapSeek', true),
      swipeLevels: boolOr('swipeLevels', true),
      swipeEpisodes: boolOr('swipeEpisodes', false),
      progressLine: boolOr('progressLine', true),
      showClock: boolOr('showClock', true),
      showNetworkSpeed: boolOr('showNetworkSpeed', true),
      autoHideControls: boolOr('autoHideControls', true),
      hideSystemBars: boolOr('hideSystemBars', true),
      portraitStyleForWide: boolOr('portraitStyleForWide', false),
      directPlay: boolOr('directPlay', false),
      autoPictureInPicture: boolOr('autoPictureInPicture', false),
      backgroundPlayback: backgroundPlayback,
      keepPlayingOnExit: keepPlayingOnExit,
      listenMode:
          boolOr('listenMode', false) ||
          backgroundPlayback ||
          keepPlayingOnExit,
      skipIntroSeconds: clampSkipSeconds(value['skipIntroSeconds'] is num
          ? value['skipIntroSeconds'] as num
          : null),
      skipOutroSeconds: clampSkipSeconds(value['skipOutroSeconds'] is num
          ? value['skipOutroSeconds'] as num
          : null),
      volumeBoost: boolOr('volumeBoost', false),
      videoFit: VideoFit.values.asNameMap()[value['videoFit']] ?? VideoFit.auto,
      adBlock: boolOr('adBlock', true),
      frameInterpolation: frameInterpolation,
      frameInterpolation60:
          boolOr('frameInterpolation60', false) || frameInterpolation,
      qualityEnhance: boolOr('qualityEnhance', false),
      desktopBindings: DesktopPlayerBindings.fromJson(value['desktopBindings']),
    );
  }
}

List<String> normalizeDanmakuWords(Object? value) {
  if (value is! List) return const [];
  final words = <String>[];
  final keys = <String>{};
  for (final entry in value) {
    if (entry is! String) continue;
    final word = entry.trim();
    if (word.length > danmakuWordLength) continue;
    final key = normalizedSearchText(word);
    if (key.isEmpty || !keys.add(key)) continue;
    words.add(word);
    if (words.length >= danmakuWordLimit) break;
  }
  return List.unmodifiable(words);
}
