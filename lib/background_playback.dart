import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'playback_session.dart';
import 'ui/player/playback_handle.dart';

/// 「退出播放页后继续播放」的接管者。
///
/// 播放页 dispose 时如果 `keepPlayingOnExit` 开着，就把整个 [PlaybackHandle]
/// 交给这个控制器托管：音频继续播，界面底部出现迷你控制条。
/// 用户点控制条 → [take] 把 handle 交回播放页继续用同一个会话，不会重新加载。
class BackgroundPlaybackController extends ChangeNotifier {
  PlaybackHandle? _handle;
  bool _appVisible = true;
  bool _disposed = false;
  bool _notifyScheduled = false;

  PlaybackHandle? get handle => _handle;
  PlaybackSession? get session => _handle?.session;
  bool get active => _handle != null;

  /// 详情页判断「这部剧已经在底部播着」用，避免重复预开、重复起播放器。
  bool matchesDrama(String dramaId, {int? episodeCount}) {
    final current = _handle?.session;
    if (current == null || current.detail.drama.id != dramaId) return false;
    return episodeCount == null ||
        current.detail.episodes.length == episodeCount;
  }

  void dock(PlaybackHandle handle, {bool deferNotify = false}) {
    if (_disposed || identical(_handle, handle)) return;
    final previous = _handle;
    if (previous != null) {
      previous.session.removeListener(_sessionChanged);
      previous.dispose();
    }
    _handle = handle;
    handle.session.setDocked(true);
    handle.session.addListener(_sessionChanged);
    handle.session.setForeground(_appVisible);
    if (deferNotify) {
      _scheduleNotify();
    } else {
      notifyListeners();
    }
  }

  void _scheduleNotify() {
    if (_notifyScheduled || _disposed) return;
    _notifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  /// 把停靠中的会话交回播放页。不销毁，播放器实例和播放位置都保留。
  PlaybackHandle? take() {
    final current = _handle;
    if (current == null) return null;
    _handle = null;
    current.session.removeListener(_sessionChanged);
    current.session.setDocked(false);
    notifyListeners();
    return current;
  }

  /// 只有同一部剧、同一集才交回，防止点错详情页把正在播的顶掉。
  PlaybackHandle? takeMatching(
    String dramaId, {
    int? episodeCount,
    int? index,
    int? episodeNumber,
  }) {
    final current = _handle?.session;
    if (current == null || current.detail.drama.id != dramaId) return null;
    if (episodeCount != null &&
        current.detail.episodes.length != episodeCount) {
      return null;
    }
    if (index != null &&
        (index < 0 ||
            index >= current.detail.episodes.length ||
            (episodeNumber != null &&
                current.detail.episodes[index].number != episodeNumber))) {
      return null;
    }
    return take();
  }

  /// 控制条上的关闭按钮：真正停掉并销毁播放器。
  void stop() {
    final current = _handle;
    if (current == null) return;
    _handle = null;
    current.session.removeListener(_sessionChanged);
    current.session.setDocked(false);
    current.dispose();
    notifyListeners();
  }

  void syncAppLifecycle(AppLifecycleState state) {
    _appVisible =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    final current = _handle;
    if (current == null) return;
    current.session.setForeground(_appVisible);
  }

  /// 锁屏、切到电视形态、切换用户资料时都要把停靠会话收掉。
  void syncEnvironment({
    required bool locked,
    required bool television,
    required int? profileEpoch,
  }) {
    final current = _handle;
    if (current == null) return;
    if (locked ||
        television ||
        profileEpoch == null ||
        !current.session.usable) {
      stop();
    }
  }

  void _sessionChanged() {
    final current = _handle;
    if (current == null) return;
    if (!current.session.usable) {
      stop();
      return;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final current = _handle;
    _handle = null;
    if (current != null) {
      current.session.removeListener(_sessionChanged);
      current.session.setDocked(false);
      current.dispose();
    }
    super.dispose();
  }
}
