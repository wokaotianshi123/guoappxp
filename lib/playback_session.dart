import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'core_bridge.dart';
import 'android_exo_player.dart';
import 'danmaku_controller.dart';
import 'danmaku_style.dart';
import 'drama_skip_range.dart';
import 'diary_service.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'media_controls.dart';
import 'models.dart';
import 'playback_loader.dart';
import 'playback_preferences.dart';
import 'playback_preloader.dart';
import 'playback_warm_cache.dart';
import 'playback_recovery.dart';
import 'playback_stream_proxy.dart';

bool audioOnly(Tracks tracks) {
  bool real(String id) => id != 'auto' && id != 'no';
  return tracks.audio.any((track) => real(track.id)) &&
      !tracks.video.any(
        (track) =>
            real(track.id) && track.albumart != true && track.image != true,
      );
}

Size? videoDisplaySize(VideoParams parameters) {
  final width = (parameters.dw ?? 0) > 0 ? parameters.dw! : parameters.w ?? 0;
  final height = (parameters.dh ?? 0) > 0 ? parameters.dh! : parameters.h ?? 0;
  if (width <= 0 || height <= 0) return null;
  final rotation = (parameters.rotate ?? 0) % 180;
  return rotation == 90
      ? Size(height.toDouble(), width.toDouble())
      : Size(width.toDouble(), height.toDouble());
}

class _StandbySlot {
  _StandbySlot(this.player);
  _StandbySlot.queue(this.index, this.plan)
    : player = null,
      open = false,
      at = DateTime(2000);

  /// mpv 待机播放器；ExoPlayer 队列槽位为 null。
  Player? player;
  int index = -1;
  PlaybackPlan? plan;

  /// mpv：媒体已打开待命；队列内核：这集已经推进内核队列。
  bool open = false;
  DateTime at = DateTime(2000);

  void reset() {
    index = -1;
    plan = null;
    open = false;
    at = DateTime(2000);
  }
}

String _diagnostic(Object error) {
  final text = error.toString().replaceAll(
    RegExp(r'[a-z]+://\S+', caseSensitive: false),
    '[地址]',
  );
  return text.length > 300 ? text.substring(0, 300) : text;
}

class PlaybackSession extends ChangeNotifier {
  PlaybackSession({
    required this.repository,
    required this.store,
    required this.detail,
    required Player player,
    Player? standby,
    Player Function()? standbyFactory,
    Player Function()? nativeFallback,
    required int index,
    double position = 0,
    bool autoplay = true,
  }) : _player = player,
       _standbyFactory = standbyFactory,
       _engaged = autoplay,
       _index = index,
       _epoch = store.profileEpoch,
       _nativeFallback = nativeFallback {
    if (standby != null) _standbys.add(_StandbySlot(standby));
    final preferences = store.playbackPreferences;
    _speed = preferences.speed;
    _quality = preferences.quality;
    _danmakuEnabled = preferences.danmaku;
    _videoFit = preferences.videoFit;
    _skipRange = store.dramaSkip(detail.drama.id);
    _unmutedVolume = store.playerVolume.clamp(1.0, 100.0);
    unawaited(_player.setVolume(_unmutedVolume));
    _loader = PlaybackLoader(repository);
    _preloader = PlaybackPreloader(repository)..addListener(_prime);
    danmaku = DanmakuController(repository)
      ..setEnabled(_danmakuEnabled)
      ..setBlockedWords(preferences.danmakuWords);
    store.addListener(_accessChanged);
    store.addListener(_syncBlockedWords);
    store.addListener(_syncMedia);
    _bind();
    _saveTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => saveProgress(quiet: true),
    );
    _healthTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_closed || !_acceptErrors || _loading || _error != null) return;
      if (_health.stalled(
        position: player.state.position,
        playing: player.state.playing && _playIntent,
        foreground: _foreground,
        now: DateTime.now(),
      )) {
        DiaryService.add(
          '[Play] 停滞检测 位置=${player.state.position.inSeconds}s '
          '播放=${player.state.playing} 缓冲=${player.state.buffering}',
        );
        unawaited(_recover('position_stalled_20s'));
      }
    });
    unawaited(play(index, position: position, playWhenReady: autoplay));
  }

  void _bind() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final size = videoDisplaySize(player.state.videoParams);
    if (size != null) _videoSize = size;
    // ExoPlayer 的 Tracks 是自拼的，不能拿来判断「是不是音频」——
    // 视频轨解码失败时它同样报「无视频」，一旦置真就再也回不来（#292）。
    if (player.platform is! AndroidExoPlayer &&
        audioOnly(player.state.tracks)) {
      _audioDetected = true;
    }
    _buffering(player.state.buffering);
    final stream = player.stream;
    _subscriptions.addAll([
      stream.error.listen(_playerError),
      stream.completed.listen(_completed),
      stream.position.listen((position) {
        if (!_closed && _openedIndex == _index && position > Duration.zero) {
          _resumePosition = position.inMilliseconds / 1000;
          if (position >= const Duration(seconds: 2)) {
            unawaited(_logVideoOutput(player.state.videoParams));
          }
        }
        // 跳过片头片尾（#344）：在进度回调里判断，避免额外定时器。
        _maybeSkipIntro(position);
        _maybeSkipOutro(position);
        _sync();
      }),
      stream.playing.listen((playing) {
        if (!playing) {
          endBoost();
          _networkSpeed = 0;
        }
        _sync();
      }),
      stream.buffering.listen((buffering) {
        _buffering(buffering);
        _sync();
      }),
      for (final changes in [stream.duration, stream.buffer, stream.rate])
        changes.listen((_) => _sync()),
      stream.tracks.listen((tracks) {
        // 同上：ExoPlayer 的 Tracks 不能作为「纯音频」判据。
        if (_audioDetected ||
            player.platform is AndroidExoPlayer ||
            !audioOnly(tracks)) {
          return;
        }
        _audioDetected = true;
        _notify();
      }),
      stream.videoParams.listen((parameters) {
        final size = videoDisplaySize(parameters);
        if (size == null || _closed) return;
        _videoSize = size;
        _notify();
        unawaited(_logVideoOutput(parameters));
      }),
    ]);
  }

  int? _networkSpeed;
  bool _speedReading = false;
  Duration? _speedResumeAt;
  DateTime? _speedResumeDeadline;

  void _holdNetworkSpeed() {
    _speedResumeAt = player.state.position;
    _speedResumeDeadline = DateTime.now().add(const Duration(seconds: 15));
  }

  String _videoOutput = '';
  String _videoOutputSession = '';

  Future<void> _logVideoOutput(VideoParams parameters) async {
    final platform = player.platform;
    if (parameters.pixelformat == null || platform is! NativePlayer) return;
    if (!player.state.playing ||
        player.state.buffering ||
        player.state.position < const Duration(seconds: 2)) {
      return;
    }
    final session = _plan?.session ?? '';
    if (session.isEmpty || session == _videoOutputSession) return;
    try {
      final values = [
        for (final name in [
          'hwdec-current',
          'current-vo',
          'video-codec',
          'container-fps',
        ])
          await platform.getProperty(name),
      ];
      if (_closed) return;
      _videoOutputSession = session;
      final line =
          '[Video] decoder=${store.playbackPreferences.televisionDecoder.name} hwdec=${values[0]} vo=${values[1]} codec=${values[2]} fps=${values[3]} format=${parameters.pixelformat} hw_format=${parameters.hwPixelformat} size=${parameters.w}x${parameters.h}';
      if (line == _videoOutput) return;
      _videoOutput = line;
      DiaryService.add(line);
    } catch (_) {}
  }

  final AppRepository repository;
  final LocalStore store;
  DramaDetail detail;
  Player _player;

  /// 待机槽位：当前集之后预开的下一集与下下集。
  ///
  /// 每个槽位持有一台待机播放器（mpv 内核）或一条内核队列项（ExoPlayer），
  /// 切集时直接换播放器 / 推进队列，不再现开播放器再等首帧。
  final List<_StandbySlot> _standbys = [];

  /// 需要更多待机播放器时的工厂（mpv 内核预开下两集用）。
  final Player Function()? _standbyFactory;

  /// ExoPlayer 内核失败时的 mpv 兜底工厂；用 mpv 内核时为 null。
  final Player Function()? _nativeFallback;

  /// 预开的集数：当前集之后常备两集。
  static const int _preloadAhead = 2;
  bool _engineFellBack = false;
  late final DanmakuController danmaku;
  late final PlaybackLoader _loader;
  late final PlaybackPreloader _preloader;
  final _recovery = PlaybackRecovery();
  final _health = PlaybackHealth();
  final int _epoch;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _saveTimer;
  Timer? _healthTimer;
  Timer? _errorTimer;
  Timer? _boostTimer;
  Timer? _stallTimer;
  Timer? _volumeTimer;
  Timer? _sleepTimer;
  Timer? _standbyIdleTimer;
  Timer? _resumeTimer;
  Timer? _seekWatchdog;
  DateTime? _pausedSince;
  DateTime? _sleepAt;
  int _sleepMinutes = 0;
  bool _sleepAtEpisodeEnd = false;
  bool _advancingSeason = false;
  Future<void> _operations = Future<void>.value();
  Future<void> _queuePush = Future<void>.value();
  // ---- 按剧独立记忆的跳过片头片尾（#344，从 guoappxpx 移植的精简实现）----
  DramaSkipRange _skipRange = DramaSkipRange.none;
  final ValueNotifier<({int id, String message})?> skipNotice = ValueNotifier(
    null,
  );
  int _skipNoticeId = 0;
  int _consumedSkipNoticeId = 0;
  int _appliedIntroSeconds = 0;
  bool _outroArmed = false;
  bool _outroSkipped = false;

  Future<void> _rates = Future<void>.value();
  int _index;
  int _openedIndex = -1;
  int _generation = 0;
  int _seekSequence = 0;
  bool _loading = true;
  bool _online = false;
  bool _localFailure = false;
  bool _loginRequired = false;
  bool _closed = false;
  bool _acceptErrors = false;
  bool _foreground = true;
  bool _visible = true;
  bool _docked = false;

  /// 这一轮加载是什么时候开始的。切前台时用它判断加载是不是卡死了。
  DateTime? _loadingSince;
  bool _playIntent = true;
  bool _pendingError = false;
  bool _boosting = false;
  bool _boostLocked = false;
  bool _locked = false;
  bool _engaged;
  bool _staleAudio = false;
  bool _audioDetected = false;
  bool _stalled = false;
  String _loadingMessage = '';

  /// 线路切换 / 刷新的临时提示，几秒后自动消失。
  ///
  /// 与 [loadingMessage] 分开：loading 只在首帧前显示，而切线路时画面可能已经
  /// 在播（旧线路还在出图），用户需要一个不遮挡画面的轻提示。
  String? _routeNotice;
  Timer? _routeNoticeTimer;
  String? _error;
  String? _saveWarning;
  String? _savedProgressKey;
  bool _savedQuietly = false;
  PlaybackPlan? _plan;
  double _openedAt = 0;
  double _speed = 1;
  int _quality = 0;
  bool _switchingRoute = false;
  int? _routeRequest;
  bool _danmakuEnabled = true;
  Size? _videoSize;
  VideoFit _videoFit = VideoFit.auto;
  double _resumePosition = 0;
  double _unmutedVolume = 100;

  Player get player => _player;

  _StandbySlot? _slotFor(int index) {
    for (final slot in _standbys) {
      if (slot.index == index) return slot;
    }
    return null;
  }

  /// 已经打开（或已入队）的待机槽位里编号最小的那个。
  _StandbySlot? get _firstOpen {
    _StandbySlot? best;
    for (final slot in _standbys) {
      if (!slot.open || slot.index < 0) continue;
      if (best == null || slot.index < best.index) best = slot;
    }
    return best;
  }

  /// 待机的播放器（mpv 内核）：相邻页显示画面用。
  Player? get standby => _firstOpen?.player;
  int get standbyIndex => _firstOpen?.index ?? -1;

  /// 某一集预开的待机播放器；没有就返回 null。
  Player? playerFor(int index) {
    final slot = _slotFor(index);
    return slot != null && slot.open ? slot.player : null;
  }

  int get index => _index;
  Episode get episode => detail.episodes[_index];
  bool get loading => _loading;
  String get loadingMessage => _loadingMessage;

  /// 线路切换 / 刷新的临时提示（几秒后自动消失）。
  String? get routeNotice => _routeNotice;
  String? get error => _error;
  bool get localFailure => _localFailure;
  bool get loginRequired => _loginRequired;
  String? get saveWarning => _saveWarning;
  bool get ready => !_loading && _error == null;

  bool get stalled => _stalled;

  bool get paused => !_playIntent;

  /// 投屏用的播放地址：指向核心的本机流服务，投屏时要把主机换成手机内网地址。
  String get streamUrl => _plan?.url ?? '';

  /// 站源给出的原始播放地址。非空时投屏直接把它交给电视，电视自己上网拉流，
  /// 手机退出 App 也不影响播放；为空说明这条线路只能经手机转发。
  String get castDirectUrl => _plan?.directUrl ?? '';

  /// 投屏到电视时显示的标题：剧名 + 当前集。
  String get castTitle {
    final name = detail.drama.title;
    final label = episode.title;
    return label.isEmpty ? name : '$name $label';
  }

  bool get boosting => _boosting;
  bool get boostLocked => _boostLocked;
  bool get locked => _locked;
  Size? get videoSize => _videoSize;
  double get aspectRatio => switch (_videoSize) {
    final size? => size.width / size.height,
    null => 9 / 16,
  };
  bool get aspectKnown => _videoSize != null;
  bool get audio => episode.audio || _audioDetected;
  VideoFit get videoFit => _videoFit;

  /// 当前剧的跳过片头片尾区间（#344）。
  DramaSkipRange get skipRange => _skipRange;
  double get speed => _speed;
  DateTime? get sleepAt => _sleepAt;
  int get sleepMinutes => _sleepMinutes;
  bool get sleepAtEpisodeEnd => _sleepAtEpisodeEnd;
  int get quality => _quality;
  bool get local => _plan?.local == true;
  List<int> get qualities => _plan?.qualities ?? const [];

  /// 当前播放线路（0 开始）与这一集的总线路数；只有多个线路时播放设置才显示切换。
  int get routeIndex => _plan?.routeIndex ?? 0;
  int get routeCount => _plan?.routeCount ?? 1;
  bool get hasRoutes => !local && routeCount > 1;
  bool get switchingRoute => _switchingRoute;
  String get routeLabel => '线路 ${routeIndex + 1}/$routeCount';
  bool get danmakuSupported => SourceSite.byId(detail.drama.source).danmaku;
  bool get danmakuEnabled => _danmakuEnabled;
  PlaybackPreferences get preferences => _preferences;
  DanmakuStyle get danmakuStyle => DanmakuStyle.of(store.playbackPreferences);
  bool get hasPrevious => _index > 0;
  bool get hasNext => _index + 1 < detail.episodes.length;

  /// 是否正在播放（含用户的播放意图，缓冲中不算停）。迷你控制条靠它切图标。
  bool get playing => _playIntent && player.state.playing;
  String get qualityLabel {
    final plan = _plan;
    if (plan != null && plan.local) {
      return plan.quality > 0 ? '本地 ${plan.quality}P' : '本地';
    }
    if (_quality > 0) return '${_quality}P';
    return plan != null && plan.quality > 0 ? '自动（${plan.quality}P）' : '自动';
  }

  double get currentPosition =>
      _openedIndex == _index && player.state.position > Duration.zero
      ? player.state.position.inMilliseconds / 1000
      : _resumePosition;

  bool get _usable => !_closed && store.profileEpoch == _epoch;

  /// 会话还能用（没关闭、用户资料没切换）。迷你控制条靠它决定要不要显示。
  bool get usable => _usable;

  /// 是否被「退出播放页后继续播放」接住、挂在底部控制条上。
  /// 挂上之后弹幕、健康检查、预加载这些前台轮询都要停。
  bool get docked => _docked;

  void setDocked(bool docked) {
    if (_closed || _docked == docked) return;
    _docked = docked;
    _syncVideoVisibility();
    _sync();
  }

  bool _current(int ticket) => _usable && ticket == _generation;

  PlaybackPreferences get _preferences => store.playbackPreferences.copyWith(
    speed: _speed,
    quality: _quality,
    danmaku: _danmakuEnabled,
    videoFit: _videoFit,
    autoAdvance: true,
    preload: true,
  );

  // ---- 跳过片头片尾核心逻辑（精简自 guoappxpx #344）----

  void _emitSkipNotice(String message) {
    if (_closed) return;
    skipNotice.value = (id: ++_skipNoticeId, message: message);
  }

  /// 取走一次尚未消费的跳过提示（供播放页弹出气泡）。
  String? takePendingSkipNotice() {
    if (_closed) return null;
    final notice = skipNotice.value;
    if (notice == null || notice.id <= _consumedSkipNoticeId) return null;
    _consumedSkipNoticeId = notice.id;
    return notice.message;
  }

  void _resetSkipEpisodeState() {
    _appliedIntroSeconds = 0;
    _outroArmed = false;
    _outroSkipped = false;
  }

  /// 片头跳过：首次播放、进度落在片头区间内时跳到片头终点。
  void _maybeSkipIntro(Duration position) {
    if (_closed || !ready || _openedIndex != _index) return;
    if (_skipRange.introSeconds <= 0 || _appliedIntroSeconds > 0) return;
    final intro = effectiveIntroSeconds(
      introSeconds: _skipRange.introSeconds,
      durationSeconds: player.state.duration.inSeconds,
    );
    if (intro <= 0) return;
    if (position.inSeconds >= intro + dramaSkipIntroTailGuardSeconds) {
      // 已经越过片头，这一集不再重复跳。
      _appliedIntroSeconds = intro;
      return;
    }
    if (position < const Duration(seconds: 1)) return;
    _appliedIntroSeconds = intro;
    unawaited(seekTo(Duration(seconds: intro)));
    _emitSkipNotice('已跳过片头');
  }

  /// 片尾跳过：进度到片尾触发点后切下一集。
  void _maybeSkipOutro(Duration position) {
    if (_closed || !ready || _openedIndex != _index || !_playIntent) return;
    if (_skipRange.outroSeconds <= 0 || _outroSkipped) return;
    final trigger = outroTriggerSeconds(
      introSeconds: _skipRange.introSeconds,
      outroSeconds: _skipRange.outroSeconds,
      durationSeconds: player.state.duration.inSeconds,
    );
    if (trigger == null) return;
    final posSec = position.inMilliseconds / 1000.0;
    if (posSec < trigger - 1) {
      _outroArmed = true;
      return;
    }
    if (!_outroArmed || posSec < trigger) return;
    _outroSkipped = true;
    final canAdvance =
        _foreground && store.playbackPreferences.autoAdvance && hasNext;
    if (!canAdvance) return;
    _emitSkipNotice('已跳过片尾');
    unawaited(play(_index + 1));
  }

  /// 当前进度距片头的秒数（供设置面板「设为片头/片尾」用）。
  int captureIntroSeconds() =>
      player.state.position.inSeconds.clamp(0, dramaSkipMaxSeconds);

  int? captureOutroSeconds() {
    final duration = player.state.duration;
    if (duration <= Duration.zero) return null;
    return (duration - player.state.position).inSeconds.clamp(
      0,
      dramaSkipMaxSeconds,
    );
  }

  /// 设置/清除当前剧的跳过区间，并持久化到本机。
  Future<void> setSkipRange(DramaSkipRange next) async {
    if (!_usable) throw StateError('当前用户已变更');
    final normalized = next.normalized();
    if (normalized == _skipRange) return;
    _skipRange = normalized;
    _resetSkipEpisodeState();
    _notify();
    try {
      await store.setDramaSkip(detail.drama.id, normalized);
    } catch (_) {
      if (_usable) {
        _skipRange = DramaSkipRange.none;
        _notify();
      }
    }
  }

  Future<void> clearSkipRange() => setSkipRange(DramaSkipRange.none);

  double get _rate => _boosting ? store.playbackPreferences.boostSpeed : _speed;

  void _buffering(bool buffering) {
    _stallTimer?.cancel();
    if (buffering) {
      _stallTimer = Timer(const Duration(milliseconds: 500), () {
        if (_closed || !player.state.buffering) return;
        _stalled = true;
        _notify();
      });
    } else if (_stalled) {
      _stalled = false;
      _notify();
    }
  }

  void _notify() {
    if (_closed) return;
    notifyListeners();
    _syncMedia();
  }

  void _accessChanged() {
    if (_closed) return;
    if (store.profileEpoch != _epoch || store.locked) {
      _preloader.clear();
      _dropStandby();
      _playIntent = false;
      endBoost();
      unawaited(player.pause());
    }
    if (store.profileEpoch != _epoch ||
        store.locked ||
        !store.allowsSource(detail.drama.source)) {
      danmaku.setPlan(null);
    }
  }

  void _syncBlockedWords() {
    if (_closed) return;
    danmaku.setBlockedWords(store.playbackPreferences.danmakuWords);
  }

  void _sync() {
    _syncDanmaku();
    _syncPreload();
    _syncMedia();
  }

  bool get _backgroundPlayback => store.playbackPreferences.backgroundPlayback;

  bool get _keepPlayingOnExit => store.playbackPreferences.keepPlayingOnExit;

  /// 停靠在底部控制条上：应用回到后台时也要继续播（等同后台播放），
  /// 但视频轨、弹幕、健康轮询这些前台专属的东西全停。
  bool get _keepsAudio =>
      _backgroundPlayback || (_docked && _keepPlayingOnExit);

  bool get _videoHidden => Platform.isIOS && !_visible && _keepsAudio;

  void _syncMedia() {
    if (_closed) return;
    final controls = MediaControls.instance;
    if (!_keepsAudio || !_engaged || !_usable || store.locked) {
      controls.release(this);
      return;
    }
    if (!_playIntent && !controls.owns(this)) return;
    final state = player.state;
    final opened = ready && _openedIndex == _index;
    controls.update(
      this,
      MediaState(
        title: detail.drama.title,
        subtitle: episode.title,
        artwork: repository.knownCover(detail.drama) ?? '',
        active: _playIntent && _error == null,
        playing: _playIntent && state.playing,
        position: opened ? state.position : Duration.zero,
        duration: opened ? state.duration : Duration.zero,
        rate: state.rate,
        hasPrevious: hasPrevious,
        hasNext: hasNext,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (_closed) return;
    switch (command) {
      case MediaCommand.play:
        if (paused) togglePlayback();
      case MediaCommand.pause:
        _pause();
      case MediaCommand.toggle:
        if (paused) {
          togglePlayback();
        } else {
          _pause();
        }
      case MediaCommand.next:
        unawaited(next());
      case MediaCommand.previous:
        unawaited(previous());
      case MediaCommand.seek:
        if (position != null) unawaited(seekTo(position));
    }
  }

  void _pause() {
    if (!_usable || !_playIntent) return;
    if (ready && player.state.playing) {
      togglePlayback();
      return;
    }
    _stop();
    _cancelResumeWatchdog();
    _pausedSince = DateTime.now();
    _scheduleStandbyIdle();
    _notify();
  }

  void _syncDanmaku() {
    if (_closed) return;
    final state = player.state;
    danmaku.update(
      position: state.position,
      duration: state.duration,
      speed: state.rate,
      playing: state.playing && _playIntent && !state.completed,
      buffering: state.buffering,
      foreground: _foreground && !_docked,
      available:
          ready &&
          _openedIndex == _index &&
          _usable &&
          !store.locked &&
          store.allowsSource(detail.drama.source),
    );
  }

  /// 起播预热缓存：把这一集开头 30 秒的分片先拉到本机，
  /// 由 [PlaybackStreamProxy] 在片段请求命中时直接回放。
  ///
  /// 当前集与预开的接下来两集都会调用它；详情页后台预开（autoplay=false）
  /// 同样会在后台把首片缓存好。
  final Set<String> _warmed = {};

  void _warmPlan(PlaybackPlan? plan) {
    if (_closed || plan == null || plan.local || plan.url.isEmpty) return;
    if (!store.playbackPreferences.preload || !_foreground) return;
    if (!_warmed.add(plan.url)) return;
    if (_warmed.length > 64) _warmed.remove(_warmed.first);
    unawaited(
      PlaybackWarmCache.instance
          .warm(
            plan.url,
            plan.headers,
            seconds: PlaybackWarmCache.defaultSeconds,
          )
          .catchError((Object _) {}),
    );
  }

  /// 还能不能再开一个待机槽位：mpv 内核靠工厂现场建播放器，
  /// ExoPlayer 内核直接在队列里多挂一集。
  bool get _canGrowStandby => _queuePlayer != null || _standbyFactory != null;

  void _resetSlot(_StandbySlot slot) {
    final plan = slot.plan;
    final player = slot.player;
    final opened = slot.open || plan != null;
    slot.reset();
    // 队列内核的槽位没有播放器，直接摘掉。
    if (player == null) _standbys.remove(slot);
    if (opened && player != null) {
      unawaited(player.stop().catchError((Object _) {}));
    }
    if (plan != null) unawaited(_release(plan.session));
  }

  void _syncPreload() {
    if (_closed) return;
    // 本地已下载的剧集同样要预加载：以前这里因为 `_plan?.local == true` 直接
    // 清空预加载，导致本地剧集每集切集都要重新打开文件、出现加载圈（#323）。
    if (!_foreground ||
        _docked ||
        !ready ||
        _openedIndex != _index ||
        !_usable ||
        store.locked ||
        !store.playbackPreferences.preload ||
        !hasNext) {
      _preloader.clear();
      return;
    }
    // 待机太久（8 分钟）的槽位直接丢掉，免得一直占着内核缓存。
    final now = DateTime.now();
    var prunedQueue = false;
    for (final slot in [..._standbys]) {
      if (slot.index < 0) continue;
      // 跳到范围外（切到更后面的集 / 往前跳）的待机槽位立刻回收。
      if (slot.index <= _index || slot.index > _index + _preloadAhead) {
        final queued = slot.player == null;
        _resetSlot(slot);
        if (queued) prunedQueue = true;
        continue;
      }
      if (slot.open && now.difference(slot.at) > const Duration(minutes: 8)) {
        final queued = slot.player == null;
        _resetSlot(slot);
        if (queued) prunedQueue = true;
      }
    }
    // 队列内核里被回收的集要从内核队列里一起摘掉，否则会继续往下播。
    if (prunedQueue) {
      final queue = _queuePlayer;
      if (queue != null) unawaited(_pushQueue(queue));
    }
    // 目标：当前集之后的下一集与下下集都在后台准备好（详情页预开同样跑）。
    int? wanted;
    for (var offset = 1; offset <= _preloadAhead; offset++) {
      final target = _index + offset;
      if (target >= detail.episodes.length) break;
      if (_slotFor(target) != null) continue;
      wanted = target;
      break;
    }
    if (wanted == null) return;
    // 没有空槽位（比如 preopen 关掉时）就只准备下一集，切集时直接取用。
    final free = _standbys.any((slot) => slot.index < 0);
    final canAdd = _canGrowStandby && _standbys.length < _preloadAhead;
    if (!free && !canAdd && _standbys.isNotEmpty) return;
    _preloader.prepare(
      detail.drama,
      detail.episodes[wanted],
      quality: _quality,
      online: _online,
    );
  }

  void _playerError(String error) {
    if (_closed || !_acceptErrors || error.trim().isEmpty) return;
    DiaryService.add('[Play] 播放器报错：${_diagnostic(error)}');
    // ExoPlayer 内核报错先尝试回退 mpv，别让用户卡在错误页（#144）。
    if (_canFallbackEngine) {
      unawaited(_fallbackEngine('player_error'));
      return;
    }
    _queueRecovery('player_error');
  }

  bool get _canFallbackEngine =>
      !_engineFellBack &&
      _nativeFallback != null &&
      !_closed &&
      _player.platform is AndroidExoPlayer;

  /// 片源自带内容密钥（官方免费短剧的 CENC/`spade` 加密）。
  ///
  /// ExoPlayer 没有挂 DRM 会话，解不了这类片源，拿到的密文会被当成
  /// NAL 解析并报 `Invalid NAL length`；mpv 能把密钥交给 FFmpeg。
  /// 这种片源直接换内核，别先让 ExoPlayer 报一次错再回退。
  bool _needsMpvEngine(PlaybackPlan plan) =>
      plan.decryptionKey.isNotEmpty &&
      !_engineFellBack &&
      _nativeFallback != null;

  /// 把当前会话切到 mpv 内核，从当前位置接着播。
  ///
  /// ExoPlayer 对某些容器/编码（老式 FLV、异常时间戳的 HLS）会直接报错，
  /// 这时不该让用户手动切内核——自动换 mpv 继续，只写一条日记。
  Future<void> _fallbackEngine(String reason) async {
    final factory = _nativeFallback;
    if (factory == null || _engineFellBack || _closed) return;
    if (_player.platform is! AndroidExoPlayer) return;
    _engineFellBack = true;
    DiaryService.add('[Play] ExoPlayer 失败（$reason），改用 mpv 继续播放');
    final previous = _player;
    final resumeAt = previous.state.position;
    final wasPlaying = _playIntent;
    // 回退期间保持「加载中」而不是报错，但必须记住原来的状态以便失败时恢复。
    _error = null;
    _loading = true;
    _loadingMessage = '正在切换播放内核';
    _notify();
    try {
      final next = factory();
      _player = next;
      _dropStandby();
      _ensureStandbySlots(factory);
      _bind();
      _applyVolume(_unmutedVolume);
      final plan = _plan;
      if (plan == null) throw StateError('缺少播放计划');
      await _configure(next, plan);
      // 关键：必须真的把媒体打开。以前这里只 seek + play，
      // 播放器是空的，界面就一直停在加载态（#292 提到的回退后卡加载）。
      await next.open(
        await _mediaOf(plan, start: resumeAt > Duration.zero ? resumeAt : null),
        play: wasPlaying,
      );
      await next.setRate(_speed);
      if (!wasPlaying) await next.pause();
      _loading = false;
      _acceptErrors = true;
      _health.reset();
      _notify();
    } catch (error) {
      DiaryService.add('[Play] 回退 mpv 失败：${_diagnostic('$error')}');
      // 回退也失败：退出加载态，交给常规恢复流程，别让界面一直转圈。
      _loading = false;
      _notify();
      _queueRecovery('engine_fallback_failed');
    } finally {
      unawaited(previous.dispose());
    }
  }

  /// 加密片源在打开前直接换成 mpv，不触发 ExoPlayer 的解析错误。
  void _adoptMpvForPlan(PlaybackPlan plan) {
    if (!_needsMpvEngine(plan)) return;
    final factory = _nativeFallback;
    if (factory == null || _closed) return;
    final previous = _player;
    _engineFellBack = true;
    final next = factory();
    _player = next;
    // ExoPlayer 内核没有独立待机播放器（构造时 standby 为 null）。加密片源
    // 切到 mpv 后必须补建待机槽位，否则待机预开直接 return —— 每集都要重新
    // open，无感连播就断了。mpv 的 _configure 会带 decryption_key，待机播放器
    // 照样能解这类 CENC 片源，预开后由 _swap() 无感交换。
    _dropStandby();
    _ensureStandbySlots(factory);
    _bind();
    _applyVolume(_unmutedVolume);
    unawaited(previous.dispose());
    DiaryService.add('[Play] 片源自带内容密钥，直接使用 mpv 内核播放');
  }

  /// 把待机槽位重建为 [count] 台工厂建的播放器（mpv 内核）。
  void _ensureStandbySlots(
    Player Function() factory, {
    int count = _preloadAhead,
  }) {
    final old = List<_StandbySlot>.of(_standbys);
    _standbys.clear();
    for (final slot in old) {
      final plan = slot.plan;
      if (plan != null) unawaited(_release(plan.session));
      final player = slot.player;
      if (player != null) unawaited(player.dispose().catchError((Object _) {}));
    }
    for (var i = 0; i < count; i++) {
      _standbys.add(_StandbySlot(factory()));
    }
  }

  void _completed(bool completed) {
    if (!completed || _loading || _closed || !_acceptErrors || _error != null) {
      return;
    }
    final duration = player.state.duration;
    final position = player.state.position;
    if (duration <= Duration.zero
        ? position <= Duration.zero
        : position < duration - const Duration(seconds: 2)) {
      _queueRecovery('early_completion');
    } else if (_foreground && hasNext && !_sleepAtEpisodeEnd) {
      unawaited(play(_index + 1));
    } else if (_foreground &&
        !_sleepAtEpisodeEnd &&
        detail.nextSeason != null) {
      unawaited(_playNextSeason());
    } else {
      final sleeping = _sleepAtEpisodeEnd;
      if (sleeping) _clearSleep();
      _stop();
      if (sleeping) _notify();
    }
  }

  void _stop() {
    _playIntent = false;
    endBoost();
    unawaited(player.pause());
    unawaited(saveProgress());
  }

  void syncSeasons(List<DramaSeason> seasons) {
    if (_closed ||
        seasons.isEmpty ||
        identical(seasons, detail.seasons) ||
        !seasons.any((season) => season.drama.id == detail.drama.id)) {
      return;
    }
    detail = DramaDetail(
      detail.drama,
      detail.episodes,
      warning: detail.warning,
      seasons: seasons,
    );
  }

  bool get switchingSeason => _advancingSeason;

  Future<void> _playNextSeason() async {
    final season = detail.nextSeason;
    if (season == null) return;
    DiaryService.add('[Play] 本季播完，切换到${season.label}');
    await _switchSeason(season, resume: false);
  }

  /// 手动切季：从这一季上次看到的位置继续。与自动播完切下一季不同，
  /// 自动切季是全新开始（resume: false）。
  Future<bool> playSeason(DramaSeason season) async {
    if (season.drama.id == detail.drama.id) return true;
    DiaryService.add('[Play] 手动切换到${season.label}');
    return _switchSeason(season, resume: true);
  }

  Future<bool> _switchSeason(DramaSeason season, {required bool resume}) async {
    if (_advancingSeason || !_usable) return false;
    _advancingSeason = true;
    final ticket = _generation;
    _dropStandby();
    _preloader.clear();
    _notify();
    try {
      await saveProgress();
      final next = await repository.detail(season.drama);
      if (!_current(ticket) || !_foreground) return false;
      if (next.episodes.isEmpty) {
        throw AppFailure('${season.label}暂时没有可播放的分集');
      }
      final watch = resume ? store.watched(season.drama.id) : null;
      final index = resumeEpisodeIndex(next.episodes, watch);
      final position =
          watch != null &&
              !watch.finished &&
              watch.episode == next.episodes[index].number
          ? watch.position
          : 0.0;
      detail = DramaDetail(
        repository.catalogUpdates.current(season.drama).merge(next.drama),
        next.episodes,
        warning: next.warning,
        seasons: detail.seasons,
      );
      _openedIndex = -1;
      _index = index;
      _online = false;
      _notify();
      await play(index, position: position);
      return true;
    } catch (error) {
      DiaryService.add('[Play] 切换${season.label}失败：${_diagnostic(error)}');
      if (_current(ticket)) _stop();
      _notify();
      return false;
    } finally {
      _advancingSeason = false;
    }
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepMinutes = 0;
    _sleepAtEpisodeEnd = false;
  }

  void setSleepTimer({int minutes = 0, bool episodeEnd = false}) {
    if (_closed) return;
    _clearSleep();
    if (episodeEnd) {
      _sleepAtEpisodeEnd = true;
    } else if (minutes > 0) {
      final after = Duration(minutes: minutes);
      _sleepMinutes = minutes;
      _sleepAt = DateTime.now().add(after);
      _sleepTimer = Timer(after, () {
        _clearSleep();
        if (!_closed) _stop();
        _notify();
      });
    }
    _notify();
  }

  void _queueRecovery(String reason) {
    if (_closed || !_acceptErrors || _error != null) return;
    _pendingError = true;
    if (!_foreground || (_errorTimer?.isActive ?? false)) return;
    final ticket = _generation;
    final position = player.state.position;
    _errorTimer = Timer(const Duration(milliseconds: 900), () {
      if (!_current(ticket) || !_foreground || !_acceptErrors) return;
      _pendingError = false;
      final state = player.state;
      if (state.playing &&
          !state.buffering &&
          (state.width ?? 0) > 0 &&
          state.position > position + const Duration(milliseconds: 300)) {
        return;
      }
      unawaited(_recover(reason));
    });
  }

  Future<void> _recover(String reason) async {
    final current = _plan;
    if (_closed ||
        !_acceptErrors ||
        !_foreground ||
        current == null ||
        _error != null) {
      return;
    }
    _acceptErrors = false;
    danmaku.setPlan(null);
    _errorTimer?.cancel();
    _pendingError = false;
    final position = currentPosition;
    final action = current.local
        ? PlaybackRecoveryAction.stop
        : _recovery.next(current);
    DiaryService.add(
      '[Play] 自动恢复 原因=$reason 处理=${action.name} 线路=${current.routeIndex + 1}/${current.routeCount}',
    );
    if (action != PlaybackRecoveryAction.stop) {
      if (action == PlaybackRecoveryAction.reopen) {
        _setRouteNotice('画面异常，正在重试当前地址…');
        await _retryCurrentPlan(position);
        return;
      }
      if (action == PlaybackRecoveryAction.alternative) {
        _setRouteNotice(
          '当前线路异常，已自动切换至线路 ${current.routeIndex + 2}/'
          '${current.routeCount}',
        );
      } else if (action == PlaybackRecoveryAction.refresh) {
        _setRouteNotice('当前线路卡顿，正在刷新播放地址…');
      }
      await play(_index, position: position, recovery: action);
      return;
    }
    _resumePosition = position;
    final ticket = _generation;
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        try {
          await saveProgress();
          _openedIndex = -1;
          await player.stop();
        } finally {
          await _release(current.session);
        }
      });
    } catch (_) {}
    if (!_current(ticket)) return;
    _loading = false;
    _localFailure = current.local;
    _loginRequired = false;
    final symptom = switch (reason) {
      'position_stalled_20s' => '画面长时间没有进度',
      'early_completion' => '视频提前结束',
      'open_exception' => '视频打开失败',
      _ => '播放器报错',
    };
    _error = current.local
        ? '$symptom，本地视频没能播放。可重试或重新下载，也可以改为在线播放。'
        : '$symptom，所有可用线路均已尝试失败。\n'
              '国内站源请在站源面板长按设为「直连」，'
              '海外站源（如 Hanime1 / MissAV / 青空）请检查代理或设为「代理」。';
    _notify();
  }

  /// 兼容管线：用同一个播放计划重开一次，不重新向站源取流。
  ///
  /// iDuanJu 在播放器报错时先重开当前地址（闪断、首包丢失大多能自愈），
  /// 失败才切线路；直接重新取流会换来一条新签名地址，旧会话反而更难恢复。
  Future<void> _retryCurrentPlan(double position) async {
    final plan = _plan;
    if (_closed || plan == null || !_foreground) return;
    final ticket = ++_generation;
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    _loading = true;
    _error = null;
    _loadingMessage = '正在重试当前地址';
    _notify();
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        await player.stop();
        await _configure(player, plan);
        await _limitCache(player, !_engaged);
        await player.open(
          await _mediaOf(
            plan,
            start: position > 0
                ? Duration(milliseconds: (position * 1000).round())
                : null,
          ),
          play: _foreground && _playIntent,
        );
        if (!_current(ticket)) return;
        _health.reset();
        _acceptErrors = true;
        _loading = false;
        await _setRate(_rate);
        _notify();
      });
    } catch (error) {
      if (!_current(ticket)) return;
      DiaryService.add('[Play] 重开当前地址失败：${_diagnostic(error)}');
      _loading = false;
      _acceptErrors = true;
      _queueRecovery('open_exception');
    }
  }

  Future<void> _release(String session) async {
    if (session.isEmpty) return;
    await repository.release(session).catchError((Object _) {});
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final next = _operations.catchError((Object _) {}).then((_) => operation());
    _operations = next;
    return next;
  }

  Future<void> _configure(Player target, PlaybackPlan plan) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    final decoder = store.playbackPreferences.televisionDecoder;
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
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('framedrop', 'vo');
      // 「硬解（修正偏蓝）」已移除，不再挂色度交换着色器（#144、#240、#244）。
      await platform.setProperty('glsl-shaders', '');
    }
    // 60 帧补帧来自糖果的开关：让 mpv 按 60fps 显示节奏做帧插值。
    // 关掉时显式回到音频同步，避免上次用完留在 display-resample。
    if (store.playbackPreferences.frameInterpolation) {
      await platform.setProperty('video-sync', 'display-resample');
      await platform.setProperty('interpolation', 'yes');
      await platform.setProperty('tscale', 'oversample');
      await platform.setProperty('display-fps-override', '60');
    } else {
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('interpolation', 'no');
      await platform.setProperty('display-fps-override', '0');
    }
    await platform.setProperty(
      'demuxer-lavf-o',
      [
        'seg_max_retry=3',
        'strict=experimental',
        'allowed_extensions=ALL',
        plan.local
            ? 'protocol_whitelist=[file,crypto,data]'
            : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
        if (plan.decryptionKey.isNotEmpty)
          'decryption_key=${plan.decryptionKey}',
      ].join(','),
    );
    await platform.setProperty('network-timeout', '20');
    if (Platform.isIOS) {
      await platform.setProperty('vid', _videoHidden ? 'no' : 'auto');
    }
  }

  Future<void> play(
    int index, {
    double position = 0,
    PlaybackRecoveryAction? recovery,
    bool playWhenReady = true,
  }) async {
    if (!_usable || index < 0 || index >= detail.episodes.length) return;
    endBoost();
    _staleAudio = false;
    // 换一集重新给 ExoPlayer 一次机会：上一集回退过不代表这一集也不行。
    // 只有当前确实还是 ExoPlayer 时才重置——已经换成 mpv 的会话别再回到 Exo。
    if (index != _index && _player.platform is AndroidExoPlayer) {
      _engineFellBack = false;
    }
    _cancelResumeWatchdog();
    if (index != _index) _online = false;
    if (recovery == null && position == 0 && !_online) {
      final slot = _slotFor(index);
      if (slot != null) {
        // ExoPlayer 队列内核：这集已经预入队，内核直接切过去（#323）。
        final queue = _queuePlayer;
        if (queue != null && slot.player == null) {
          return _advanceQueue(queue, slot, index, playWhenReady);
        }
        // mpv 待机播放器：已经预开好了，直接换播放器，零加载。
        if (slot.open && slot.player != null && slot.plan != null) {
          return _swap(slot, index, playWhenReady);
        }
      }
    }
    _dropStandby();
    final warmed = recovery == null
        ? _preloader.take(
            detail.drama,
            detail.episodes[index],
            quality: _quality,
            online: _online,
          )
        : null;
    _preloader.clear();
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    danmaku.setPlan(null);
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    if (recovery == null) {
      _recovery
        ..compat =
            store.playbackPreferences.playbackEngine == PlaybackEngine.compat
        ..reset();
      _playIntent = playWhenReady;
    }
    _resumePosition = position;
    _openedAt = position;
    // 切集时沿用当前选中的线路，避免默认回到线路 1。
    final keepRoute = _plan?.routeIndex ?? 0;
    _index = index;
    _loading = true;
    _loadingSince = DateTime.now();
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loadingMessage = switch (recovery) {
      PlaybackRecoveryAction.alternative when _routeRequest != null => '正在切换线路',
      PlaybackRecoveryAction.alternative => '正在切换备用线路',
      PlaybackRecoveryAction.refresh => '正在重新获取播放地址',
      _ => '',
    };
    _notify();
    PlaybackPlan? prepared;
    PlaybackPlan? retained;
    var installed = false;
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        await saveProgress();
        if (!_current(ticket)) return;
        _openedIndex = -1;
        await player.pause();
        final previous = _plan;
        _plan = null;
        if (recovery == PlaybackRecoveryAction.alternative) {
          retained = previous;
        } else if (previous != null) {
          await _release(previous.session);
        }
      });
      if (!_current(ticket)) return;
      prepared = retained != null
          ? switch (_routeRequest) {
              final route? => await _loader.selectRoute(retained!, route),
              null => await _loader.fallback(retained!),
            }
          : warmed != null
          ? await _loader.use(warmed)
          : await _loader
                .load(
                  detail.drama,
                  detail.episodes[index],
                  quality: _quality,
                  online: _online,
                  adBlock: store.playbackPreferences.adBlock,
                  routeIndex: keepRoute,
                  force: recovery == PlaybackRecoveryAction.refresh,
                )
                // 切网 / 切后台后，底层 HTTP 请求可能一直挂着不返回。
                // 没有超时兜底的话 `_loading` 永远为真，界面就一直转圈（#336）。
                .timeout(
                  const Duration(seconds: 25),
                  onTimeout: () => throw AppFailure('解析播放地址超时，请检查网络后重试'),
                );
      if (prepared == null) {
        unawaited(player.stop());
        return;
      }
      final plan = prepared;
      await _serialize(() async {
        if (!_current(ticket)) {
          await _release(plan.session);
          return;
        }
        if (plan.url.isEmpty) throw AppFailure('站源未返回播放地址，请重试');
        _adoptMpvForPlan(plan);
        await _configure(player, plan);
        await _limitCache(player, !_engaged);
        await _selectAudio(player, true);
        _plan = plan;
        installed = true;
        _acceptErrors = true;
        await player.open(
          await _mediaOf(
            plan,
            start: position > 0
                ? Duration(milliseconds: (position * 1000).round())
                : null,
          ),
          play: _foreground && _playIntent,
        );
        if (!_current(ticket)) return;
        _openedIndex = index;
        _resetSkipEpisodeState();
        _skipRange = store.dramaSkip(detail.drama.id);
        _warmPlan(plan);
        _health.reset();
        await _setRate(_rate);
        if (!_current(ticket)) return;
        _loading = false;
        _notify();
        danmaku.setPlan(plan);
        _syncDanmaku();
        // 打开一集就立刻在后台准备接下来的两集（详情页后台预开同样跑）。
        _syncPreload();
      });
    } catch (error) {
      if (_current(ticket)) {
        if (prepared != null && identical(_plan, prepared)) {
          _acceptErrors = true;
          _queueRecovery('open_exception');
        } else {
          if (prepared != null) await _release(prepared.session);
          if (_current(ticket)) {
            DiaryService.add('[Play] 无法播放：${_diagnostic(error)}');
            _loading = false;
            _localFailure = error is AppFailure && error.code == 'local_media';
            _loginRequired =
                error is AppFailure && error.code == 'source_login';
            _error = error is AppFailure ? error.message : '无法播放这一集，请重试或换一集。';
            _notify();
          }
        }
      } else if (prepared != null && !installed) {
        await _release(prepared.session);
      }
    } finally {
      if (warmed != null && !installed) await _release(warmed.session);
      if (retained != null) await _release(retained!.session);
    }
  }

  Future<void> _swap(_StandbySlot slot, int index, bool playWhenReady) async {
    final plan = slot.plan!;
    final next = slot.player!;
    final previous = _player;
    final previousPlan = _plan;
    final volume = previous.state.volume;
    unawaited(saveProgress());
    _preloader.clear();
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _playIntent = playWhenReady;
    _resumePosition = 0;
    _openedAt = 0;
    _index = index;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    // 切走的当前播放器留在原槽位里当空槽，等下一轮预开复用。
    slot
      ..player = previous
      ..reset();
    _player = next;
    _plan = plan;
    _bind();
    _openedIndex = index;
    _resetSkipEpisodeState();
    _skipRange = store.dramaSkip(detail.drama.id);
    _warmPlan(plan);
    _acceptErrors = true;
    final stopping = previous.stop().catchError((Object _) {});
    if (previousPlan != null) unawaited(_release(previousPlan.session));
    danmaku.setPlan(plan);
    _notify();
    _syncDanmaku();
    try {
      await _limitCache(next, false);
      await next.setVolume(volume);
      await _setRate(_rate);
      await stopping;
      await _selectAudio(next, true);
      if (_current(ticket) && _foreground && _playIntent) await next.play();
    } catch (_) {
      if (_current(ticket)) _queueRecovery('open_exception');
    }
    _syncPreload();
  }

  /// 队列内核推进下一集：内核已经把接下来两集准备好了，这里只做状态同步，
  /// 不重新 open、不出现加载圈（#323）。
  Future<void> _advanceQueue(
    SeamlessQueuePlayer queue,
    _StandbySlot slot,
    int index,
    bool playWhenReady,
  ) async {
    final plan = slot.plan;
    final previousPlan = _plan;
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _playIntent = playWhenReady;
    _resumePosition = 0;
    _openedAt = 0;
    _index = index;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    _standbys.remove(slot);
    _openedIndex = index;
    _resetSkipEpisodeState();
    _skipRange = store.dramaSkip(detail.drama.id);
    _acceptErrors = true;
    if (plan != null) {
      _plan = plan;
      danmaku.setPlan(plan);
    }
    _warmPlan(plan);
    if (previousPlan != null && plan != null) {
      unawaited(_release(previousPlan.session));
    }
    _notify();
    _syncDanmaku();
    try {
      final advanced = await queue.advanceToItem('E$index', play: false);
      if (!advanced) {
        // 内核那边队列里没有这集（比如预入队失败），退回常规切集。
        if (_current(ticket)) {
          if (plan != null) {
            unawaited(_release(plan.session));
            _plan = previousPlan;
          }
          await play(index, playWhenReady: playWhenReady);
        }
        return;
      }
      if (!_current(ticket)) return;
      if (playWhenReady && _foreground && _playIntent) await _player.play();
      _syncPreload();
    } catch (_) {
      if (_current(ticket)) {
        if (plan != null) {
          unawaited(_release(plan.session));
          _plan = previousPlan;
        }
        await play(index, playWhenReady: playWhenReady);
      }
    }
  }

  void _prime() {
    if (_closed || !_preloader.ready) return;
    int? target;
    for (var offset = 1; offset <= _preloadAhead; offset++) {
      final candidate = _index + offset;
      if (candidate >= detail.episodes.length) break;
      if (_slotFor(candidate) == null) {
        target = candidate;
        break;
      }
    }
    if (target == null) return;
    // 没有可用槽位（preopen 关掉时）：把计划留在预加载器里，切集 play() 取用。
    _StandbySlot? free;
    for (final slot in _standbys) {
      if (slot.index < 0 && slot.player != null) {
        free = slot;
        break;
      }
    }
    final queue = _queuePlayer;
    if (queue == null && free == null && _standbyFactory == null) return;
    final plan = _preloader.take(
      detail.drama,
      detail.episodes[target],
      quality: _quality,
      online: _online,
    );
    if (plan == null) {
      _syncPreload();
      return;
    }
    // ExoPlayer 内核没有独立待机播放器，用内核自己的队列预入队（#323）。
    if (queue != null) {
      // 加密片源交给 mpv 解，ExoPlayer 队列装进去只会报 NAL 损坏；
      // 不预入队，切集时走常规 play() 再换内核。
      if (plan.decryptionKey.isNotEmpty) {
        unawaited(_release(plan.session));
        return;
      }
      _standbys.add(_StandbySlot.queue(target, plan));
      _warmPlan(plan);
      unawaited(_pushQueue(queue));
      _syncPreload();
      return;
    }
    if (free == null) {
      final factory = _standbyFactory;
      if (factory == null || _standbys.length >= _preloadAhead) {
        unawaited(_release(plan.session));
        return;
      }
      free = _StandbySlot(factory());
      _standbys.add(free);
    }
    free
      ..index = target
      ..plan = plan
      ..open = false
      ..at = DateTime(2000);
    unawaited(_openStandby(free, plan));
    _syncPreload();
  }

  /// ExoPlayer 内核的预入队：把接下来的两集按顺序交给内核队列，
  /// 切集时内核直接切，Dart 侧不用重新 open（#323）。
  Future<void> _pushQueue(SeamlessQueuePlayer queue) {
    final next = _queuePush
        .catchError((Object _) {})
        .then((_) => _writeQueue(queue));
    _queuePush = next;
    return next;
  }

  Future<void> _writeQueue(SeamlessQueuePlayer queue) async {
    if (_closed) return;
    final slots = [
      for (final slot in _standbys)
        if (slot.player == null && slot.index >= 0 && slot.plan != null) slot,
    ]..sort((a, b) => a.index.compareTo(b.index));
    if (slots.isEmpty) {
      // 槽位全被回收了：内核队列里也别留着旧集。
      await queue.clearNextItem().catchError((Object _) {});
      return;
    }
    final entries = <(_StandbySlot, SeamlessQueueItem)>[];
    for (final slot in slots) {
      final plan = slot.plan;
      if (plan == null) continue;
      try {
        final media = await _mediaOf(plan);
        entries.add((
          slot,
          SeamlessQueueItem(
            url: media.uri,
            headers: media.httpHeaders ?? const {},
            tag: 'E${slot.index}',
          ),
        ));
      } catch (_) {
        // 拿不到地址就跳过这一集，切集时退回常规 open。
      }
    }
    if (_closed || _queuePlayer != queue) return;
    final live = [
      for (final entry in entries)
        if (_standbys.contains(entry.$1) && entry.$1.plan != null) entry,
    ];
    if (live.isEmpty) return;
    try {
      await queue.setQueue([for (final entry in live) entry.$2]);
      if (_closed || _queuePlayer != queue) return;
      final now = DateTime.now();
      for (final entry in live) {
        final slot = entry.$1;
        if (!_standbys.contains(slot) || slot.plan == null) continue;
        slot
          ..open = true
          ..at = now;
      }
    } catch (_) {
      // 入队失败：清掉还没入队的槽位，切集时退回常规 play()。
      for (final slot in slots) {
        if (_standbys.contains(slot) && slot.plan != null) _resetSlot(slot);
      }
    }
  }

  /// 当前播放器是否支持内核队列（目前只有 Android ExoPlayer）。
  SeamlessQueuePlayer? get _queuePlayer {
    final platform = _player.platform;
    if (platform is SeamlessQueuePlayer) return platform as SeamlessQueuePlayer;
    return null;
  }

  Future<void> _openStandby(_StandbySlot slot, PlaybackPlan plan) async {
    final player = slot.player;
    if (player == null) return;
    try {
      await _configure(player, plan);
      await _limitCache(player, true);
      await _selectAudio(player, false);
      await player.open(await _mediaOf(plan), play: false);
    } catch (_) {
      if (identical(slot.plan, plan)) _resetSlot(slot);
      return;
    }
    if (_closed || !identical(slot.plan, plan)) {
      // 打开过程中槽位被回收了：别留着后台播放器占资源。
      if (!identical(slot.plan, plan)) {
        unawaited(player.stop().catchError((Object _) {}));
      }
      return;
    }
    slot
      ..open = true
      ..at = DateTime.now();
    _warmPlan(plan);
    _notify();
  }

  void _dropStandby() {
    _cancelStandbyIdle();
    for (final slot in [..._standbys]) {
      final plan = slot.plan;
      final player = slot.player;
      final opened = slot.open || plan != null;
      slot.reset();
      if (player == null) {
        _standbys.remove(slot);
        continue;
      }
      if (opened) unawaited(player.stop().catchError((Object _) {}));
      if (plan != null) unawaited(_release(plan.session));
    }
    // 队列内核里预入队的集也要撤掉，否则会跟着播下去。
    final queue = _queuePlayer;
    if (queue != null) {
      unawaited(queue.clearNextItem().catchError((Object _) {}));
    }
  }

  Future<void> _limitCache(Player target, bool limited) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    await platform.setProperty(
      'demuxer-max-bytes',
      '${(limited ? 4 : 32) * 1024 * 1024}',
    );
  }

  /// 给播放地址套上去广告代理。
  ///
  /// 去广告原本只在 Go 核心自己开的本地流会话里生效，JS / PY 沙箱返回的是
  /// 站源原始直链，核心那层完全不介入——所以「设置里开了去广告，沙箱源照样
  /// 有广告」。这里统一在 Dart 层包一层 HLS 代理，不管源是内核还是沙箱，
  /// 只要经播放器播出就都走同一条清洗逻辑。
  ///
  /// 非 HLS（mp4 等）与关闭开关时原样返回，不产生额外请求。
  Future<Media> _mediaOf(PlaybackPlan plan, {Duration? start}) async {
    var url = plan.url;
    if (!plan.local) {
      try {
        final prefs = store.playbackPreferences;
        url = await PlaybackStreamProxy.instance.wrap(
          plan.url,
          enabled: prefs.adBlock || prefs.preload,
          filterAds: prefs.adBlock,
          headers: plan.headers,
        );
      } catch (_) {
        // 代理起不来时退回原地址：宁可没去广告，也不能不能播。
        url = plan.url;
      }
    }
    return Media(url, httpHeaders: plan.headers, start: start);
  }

  Future<int?> networkSpeed() async {
    final platform = player.platform;
    if (_closed || local || platform is! NativePlayer) return null;
    if (_speedReading || _loading || !_foreground || !player.state.playing) {
      return _networkSpeed;
    }
    final resumeAt = _speedResumeAt;
    if (resumeAt != null) {
      final progressed =
          player.state.position > resumeAt + const Duration(milliseconds: 500);
      if (!progressed && DateTime.now().isBefore(_speedResumeDeadline!)) {
        return _networkSpeed;
      }
      _speedResumeAt = null;
      _speedResumeDeadline = null;
    }
    if (player.state.buffering) return _networkSpeed;
    _speedReading = true;
    try {
      final value = await platform.getProperty('cache-speed');
      final speed = double.tryParse(value)?.round();
      if (speed != null) _networkSpeed = speed;
      return _networkSpeed;
    } catch (_) {
      return _networkSpeed;
    } finally {
      _speedReading = false;
    }
  }

  Future<void> _selectAudio(Player target, bool enabled) async {
    final platform = target.platform;
    if (platform is! NativePlayer || !Platform.isIOS) return;
    await platform.setProperty('aid', enabled ? 'auto' : 'no');
  }

  void start(int index, {double position = 0}) {
    if (!_usable) return;
    final wasEngaged = _engaged;
    _engaged = true;
    if (index != _index ||
        (position - _openedAt).abs() > .5 ||
        _error != null) {
      unawaited(play(index, position: position));
      return;
    }
    _playIntent = true;
    if (!wasEngaged) unawaited(_limitCache(player, false));
    if (ready) unawaited(player.play());
  }

  Future<void> retry() =>
      play(_index, position: currentPosition, playWhenReady: true);

  Future<void> retryFromStart() => play(_index);

  Future<void> switchOnline() {
    _online = true;
    return retry();
  }

  Future<bool> next() async {
    if (!hasNext) return false;
    await play(_index + 1);
    return true;
  }

  Future<bool> previous() async {
    if (!hasPrevious) return false;
    await play(_index - 1);
    return true;
  }

  void togglePlayback() {
    if (!_usable || !ready) return;
    endBoost();
    _playIntent = !player.state.playing;
    _health.reset();
    if (_playIntent) {
      _cancelStandbyIdle();
      final paused = _takePausedSeconds();
      if (paused >= 5) DiaryService.add('[Play] 恢复播放，已暂停 $paused 秒');
      if (!local && paused >= 5) _armResumeWatchdog();
      _holdNetworkSpeed();
    } else {
      _cancelResumeWatchdog();
      _pausedSince = DateTime.now();
      _scheduleStandbyIdle();
    }
    if (_playIntent && player.state.completed) {
      unawaited(play(_index));
      return;
    }
    if (_playIntent && _staleAudio) {
      _staleAudio = false;
      final position = player.state.position;
      if (player.state.duration > Duration.zero && position > Duration.zero) {
        unawaited(
          player
              .seek(position)
              .then(
                (_) => player.state.playing
                    ? Future<void>.value()
                    : player.playOrPause(),
              )
              .catchError((Object _) {}),
        );
      } else {
        unawaited(player.playOrPause());
      }
    } else {
      unawaited(player.playOrPause());
    }
    if (!_playIntent) unawaited(saveProgress());
    _syncDanmaku();
  }

  int _takePausedSeconds() {
    final since = _pausedSince;
    _pausedSince = null;
    if (since == null) return 0;
    return DateTime.now().difference(since).inSeconds;
  }

  void _armResumeWatchdog() {
    _cancelResumeWatchdog();
    final position = player.state.position;
    _resumeTimer = Timer(const Duration(seconds: 5), () {
      _resumeTimer = null;
      if (_closed || !_playIntent) return;
      if (player.state.position > position) return;
      DiaryService.add('[Play] 恢复后 5 秒没有进展，重新加载当前集');
      unawaited(_reviveCurrent());
    });
  }

  void _cancelResumeWatchdog() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
  }

  Future<void> _reviveCurrent() =>
      _reopen(Duration(milliseconds: (_resumePosition * 1000).round()));

  Future<void> _reopen(Duration target) async {
    final position = target.inMilliseconds / 1000;
    final plan = _plan;
    if (plan == null || plan.local || plan.url.isEmpty) {
      if (!local) await play(_index, position: position);
      return;
    }
    try {
      _health.reset();
      _staleAudio = false;
      await player.open(
        await _mediaOf(
          plan,
          start: position > 0
              ? Duration(milliseconds: (position * 1000).round())
              : null,
        ),
        play: _foreground && _playIntent,
      );
      _openedIndex = _index;
    } catch (_) {
      if (_closed) return;
      await play(_index, position: position);
    }
  }

  void _scheduleStandbyIdle() {
    _cancelStandbyIdle();
    if (_standbys.every((slot) => slot.index < 0)) return;
    _standbyIdleTimer = Timer(const Duration(minutes: 1), () {
      _standbyIdleTimer = null;
      if (_closed || _playIntent) return;
      if (_standbys.every((slot) => slot.index < 0)) return;
      _dropStandby();
    });
  }

  void _cancelStandbyIdle() {
    _standbyIdleTimer?.cancel();
    _standbyIdleTimer = null;
  }

  Future<bool> seekTo(Duration target) async {
    if (!_usable || !ready) return false;
    _cancelResumeWatchdog();
    final ticket = ++_seekSequence;
    final generation = _generation;
    danmaku.beginSeek();
    var succeeded = false;
    try {
      await player.seek(target);
      succeeded = true;
    } catch (error) {
      DiaryService.add('[Play] 跳转失败 目标=${target.inSeconds}s：$error');
    } finally {
      if (!_closed && ticket == _seekSequence && generation == _generation) {
        danmaku.endSeek(succeeded ? target : player.state.position);
      }
    }
    if (succeeded && ticket == _seekSequence) _watchSeek(target);
    return succeeded;
  }

  void _watchSeek(Duration target) {
    _seekWatchdog?.cancel();
    final ticket = _seekSequence;
    Duration? settled;
    _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
      if (!_seekWatchStillValid(ticket)) return;
      settled = player.state.position;
      _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
        _seekWatchdog = null;
        if (!_seekWatchStillValid(ticket)) return;
        final position = player.state.position;
        if ((position - target).abs() <= const Duration(seconds: 2)) return;
        if (position > settled! + const Duration(milliseconds: 800)) return;
        DiaryService.add(
          '[Play] 跳转未生效 目标=${target.inSeconds}s '
          '位置=${position.inSeconds}s，重新打开当前线路',
        );
        unawaited(_reopen(target));
      });
    });
  }

  bool _seekWatchStillValid(int ticket) =>
      !_closed &&
      ticket == _seekSequence &&
      _playIntent &&
      _foreground &&
      !_loading &&
      _error == null;

  Duration? seekBy(int seconds) {
    final duration = player.state.duration;
    if (!ready || duration <= Duration.zero) return null;
    final target = Duration(
      milliseconds: (player.state.position.inMilliseconds + seconds * 1000)
          .clamp(0, duration.inMilliseconds),
    );
    unawaited(seekTo(target));
    return target;
  }

  Future<void> _setRate(double value) {
    _rates = _rates
        .catchError((Object _) {})
        .then((_) => player.setRate(value));
    return _rates.catchError((Object _) {});
  }

  void beginBoost() {
    if (!ready || _boostTimer != null || _boosting) return;
    _boostTimer = Timer(const Duration(milliseconds: 350), () {
      _boostTimer = null;
      if (_closed ||
          !ready ||
          !player.state.playing ||
          player.state.completed) {
        return;
      }
      _boosting = true;
      unawaited(_setRate(_rate));
      _notify();
    });
  }

  void holdBoost() {
    if (!_usable || _boosting) return;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = true;
    unawaited(_setRate(_rate));
    _notify();
  }

  void setBoostLocked(bool locked) {
    if (_boostLocked == locked) return;
    if (locked) {
      holdBoost();
      _boostLocked = true;
      _notify();
    } else {
      _boostLocked = false;
      endBoost();
      _notify();
    }
  }

  void setLocked(bool locked) {
    if (_locked == locked) return;
    _locked = locked;
    _notify();
  }

  bool endBoost() {
    if (_boostLocked) return false;
    final boosted = _boosting;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = false;
    if (boosted) {
      unawaited(_setRate(_speed));
      _notify();
    }
    return boosted;
  }

  void setVolume(double value) {
    final volume = value.clamp(0.0, 100.0);
    if (volume > 0) {
      _unmutedVolume = volume;
      _volumeTimer?.cancel();
      _volumeTimer = Timer(const Duration(milliseconds: 500), _saveVolume);
    }
    _applyVolume(volume);
  }

  void _saveVolume() {
    _volumeTimer = null;
    unawaited(store.setPlayerVolume(_unmutedVolume).catchError((Object _) {}));
  }

  void _applyVolume(double volume) {
    if (!player.state.playing) _staleAudio = true;
    unawaited(player.setVolume(volume));
  }

  double changeVolume(double delta) {
    final volume = (player.state.volume + delta).clamp(0.0, 100.0);
    setVolume(volume);
    return volume;
  }

  double toggleMute() {
    final current = player.state.volume;
    if (current > 0) _unmutedVolume = current;
    final target = current > 0 ? 0.0 : _unmutedVolume;
    _applyVolume(target);
    return target;
  }

  Future<void> _savePreferences(PlaybackPreferences preferences) async {
    if (!_usable) throw StateError('当前用户已变更');
    await store.setPlaybackPreferences(preferences);
    if (!_usable) throw StateError('当前用户已变更');
  }

  Future<void> setSpeed(double value) async {
    if (value == _speed) return;
    await _savePreferences(_preferences.copyWith(speed: value));
    _speed = value;
    _notify();
    if (!_boosting) await _setRate(value);
  }

  Future<void> setVideoFit(VideoFit value) async {
    if (value == _videoFit) return;
    final previous = _videoFit;
    _videoFit = value;
    _notify();
    try {
      await _savePreferences(_preferences);
    } catch (_) {
      if (_videoFit == value) {
        _videoFit = previous;
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setQuality(int value) async {
    if (value == _quality) return;
    await _savePreferences(_preferences.copyWith(quality: value));
    _quality = value;
    _preloader.clear();
    _notify();
    if (_plan?.local == true) return;
    await play(
      _index,
      position: currentPosition,
      playWhenReady: _error != null || player.state.playing,
    );
  }

  /// 切到这一集的第 [route] 条线路，从当前位置接着播。
  ///
  /// 走的是与自动恢复同一条通道（先存进度、保留旧会话、装上新会话），
  /// 所以切线路不会丢进度，也不会在切换期间把画面停在旧流上。
  /// 显示一条几秒后自动消失的线路提示。
  void _setRouteNotice(String text) {
    _routeNoticeTimer?.cancel();
    _routeNotice = text;
    _notify();
    _routeNoticeTimer = Timer(const Duration(seconds: 4), () {
      _routeNotice = null;
      _notify();
    });
  }

  /// 手动切换线路：进度保留，切完给一条文字提示。
  Future<void> selectRoute(int route) async {
    final current = _plan;
    if (_closed || _switchingRoute || current == null || current.local) return;
    if (!_usable || route < 0 || route >= routeCount) return;
    if (route == current.routeIndex) return;
    _switchingRoute = true;
    _routeRequest = route;
    _setRouteNotice('正在切换到线路 ${route + 1}/$routeCount');
    try {
      await play(
        _index,
        position: currentPosition,
        recovery: PlaybackRecoveryAction.alternative,
        playWhenReady: _error != null || player.state.playing,
      );
      // 用户手动换线不该算进「自动恢复已试过几条备线」的次数。
      _recovery.reset();
    } finally {
      _routeRequest = null;
      _switchingRoute = false;
      _notify();
    }
  }

  Future<void> toggleDanmaku() async {
    if (!danmakuSupported) return;
    final enabled = !_danmakuEnabled;
    await _savePreferences(_preferences.copyWith(danmaku: enabled));
    _danmakuEnabled = enabled;
    danmaku.setEnabled(enabled);
    _syncDanmaku();
    _notify();
  }

  Future<void> setDanmakuScale(double value) async {
    final scale = value.clamp(danmakuScaleMin, danmakuScaleMax);
    await _savePreferences(_preferences.copyWith(danmakuScale: scale));
    _notify();
  }

  Future<void> setDanmakuColor(int value) async {
    await _savePreferences(_preferences.copyWith(danmakuColor: value));
    _notify();
  }

  Future<void> setDanmakuOpacity(double value) async {
    final opacity = value.clamp(.1, 1.0);
    await _savePreferences(_preferences.copyWith(danmakuOpacity: opacity));
    _notify();
  }

  Future<void> setDanmakuBold(bool value) async {
    await _savePreferences(_preferences.copyWith(danmakuBold: value));
    _notify();
  }

  Future<void> setDanmakuStroke(double value) async {
    final stroke = value.clamp(danmakuStrokeMin, danmakuStrokeMax);
    await _savePreferences(_preferences.copyWith(danmakuStroke: stroke));
    _notify();
  }

  Future<void> setDanmakuShadow(double value) async {
    final shadow = value.clamp(danmakuShadowMin, danmakuShadowMax);
    await _savePreferences(_preferences.copyWith(danmakuShadow: shadow));
    _notify();
  }

  Future<void> setDanmakuSpeed(double value) async {
    final speed = value.clamp(danmakuSpeedMin, danmakuSpeedMax);
    await _savePreferences(_preferences.copyWith(danmakuSpeed: speed));
    _notify();
  }

  Future<void> setDanmakuCoverage(DanmakuCoverage value) async {
    await _savePreferences(_preferences.copyWith(danmakuCoverage: value));
    _notify();
  }

  Future<void> setDanmakuWords(List<String> words) async {
    final normalized = normalizeDanmakuWords(words);
    await _savePreferences(_preferences.copyWith(danmakuWords: normalized));
    _notify();
  }

  void setForeground(bool visible) {
    if (_closed) return;
    _setVisible(visible);
    final foreground = visible || _keepsAudio;
    if (_foreground == foreground) return;
    DiaryService.add(foreground ? '[Play] 应用回到前台' : '[Play] 应用不可见，暂停播放');
    _foreground = foreground;
    _health.reset();
    _sync();
    if (!foreground) {
      endBoost();
      _playIntent = false;
      _pausedSince = DateTime.now();
      _cancelResumeWatchdog();
      _cancelStandbyIdle();
      _dropStandby();
      _preloader.clear();
      unawaited(player.pause());
      unawaited(saveProgress());
    } else {
      _holdNetworkSpeed();
      if (_pendingError) _queueRecovery('foreground_pending_error');
      // 切网 / 切后台回来时，之前挂起的加载请求多半已经死了。
      // 超过 8 秒还在加载就重来一次，别让用户一直看转圈（#336）。
      if (_loading && _openedIndex != _index) {
        final stalled =
            _loadingSince != null &&
            DateTime.now().difference(_loadingSince!) >
                const Duration(seconds: 8);
        if (stalled) {
          DiaryService.add('[Play] 回到前台仍在加载，重新解析播放');
          unawaited(_reloadAfterForeground());
        }
      }
    }
  }

  /// 回到前台后重新拉一次当前集，专治切网导致请求悬挂（#336）。
  Future<void> _reloadAfterForeground() async {
    if (_closed || !_loading) return;
    _loadingSince = DateTime.now();
    final index = _index;
    final position = _resumePosition;
    try {
      await play(index, position: position, playWhenReady: _playIntent);
    } catch (_) {}
  }

  void _setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible && _keepsAudio) {
      DiaryService.add('[Play] 应用不可见，后台继续播放');
    }
    _syncVideoVisibility();
  }

  /// iOS 上「后台播放 / 停靠在底部控制条」时把视频轨关掉，只留音频。
  void _syncVideoVisibility() {
    if (!Platform.isIOS) return;
    for (final target in [
      _player,
      ..._standbys.map((slot) => slot.player).nonNulls,
    ]) {
      final platform = target.platform;
      if (platform is! NativePlayer) continue;
      unawaited(
        platform
            .setProperty('vid', _videoHidden ? 'no' : 'auto')
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> saveProgress({bool quiet = false}) async {
    if (!_engaged || _openedIndex < 0 || store.profileEpoch != _epoch) return;
    final position = player.state.position.inMilliseconds / 1000;
    final duration = player.state.duration.inMilliseconds / 1000;
    if (position < .1) return;
    final key = '${detail.drama.id}:$_openedIndex:$position:$duration';
    if (_savedProgressKey == key &&
        _saveWarning == null &&
        (quiet || !_savedQuietly)) {
      return;
    }
    final entry = WatchEntry(
      drama: repository.catalogUpdates.current(detail.drama),
      episode: detail.episodes[_openedIndex].number,
      position: position,
      duration: duration,
      updatedAt: DateTime.now(),
    );
    try {
      await store.saveWatch(entry, quiet: quiet);
      _savedProgressKey = key;
      _savedQuietly = quiet;
      if (_saveWarning != null) {
        _saveWarning = null;
        _notify();
      }
    } catch (_) {
      if (_saveWarning == null) {
        _saveWarning = '观看进度尚未保存，请检查存储空间后重试。';
        _notify();
      }
    }
  }

  @override
  void dispose() {
    if (_closed) return;
    // 先把声音停掉：真正的 player.dispose() 排在串行操作之后，遇到在途的
    // 网络请求会拖十几秒，这段时间页面已经没了、声音还在放。
    unawaited(player.pause().catchError((Object _) {}));
    for (final slot in _standbys) {
      final standbyPlayer = slot.player;
      if (standbyPlayer != null) {
        unawaited(standbyPlayer.pause().catchError((Object _) {}));
      }
    }
    unawaited(saveProgress());
    _closed = true;
    _generation++;
    store.removeListener(_accessChanged);
    store.removeListener(_syncBlockedWords);
    store.removeListener(_syncMedia);
    MediaControls.instance.release(this);
    _saveTimer?.cancel();
    _healthTimer?.cancel();
    _errorTimer?.cancel();
    _boostTimer?.cancel();
    _stallTimer?.cancel();
    _seekWatchdog?.cancel();
    _volumeTimer?.cancel();
    _sleepTimer?.cancel();
    _standbyIdleTimer?.cancel();
    _resumeTimer?.cancel();
    if (_volumeTimer != null) _saveVolume();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    danmaku.dispose();
    _preloader.dispose();
    final session = _plan?.session ?? '';
    unawaited(_release(session));
    final standbyPlans = [
      for (final slot in _standbys)
        if (slot.plan != null) slot.plan!.session,
    ];
    for (final plan in standbyPlans) {
      unawaited(_release(plan));
    }
    final standbys = [
      for (final slot in _standbys)
        if (slot.player != null) slot.player!,
    ];
    unawaited(_loader.close().catchError((Object _) {}));
    unawaited(
      _operations.catchError((Object _) {}).then((_) async {
        await _rates.catchError((Object _) {});
        await player.dispose();
        for (final standby in standbys) {
          await standby.dispose();
        }
      }),
    );
    super.dispose();
  }
}
