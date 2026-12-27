import 'models.dart';
import 'playback_preferences.dart';

enum PlaybackRecoveryAction { alternative, refresh, reopen, stop }

class PlaybackRecovery {
  PlaybackRecovery({this.compat = false});

  static const maxAttempts = 3;
  int _attempts = 0;
  bool _refreshed = false;
  bool _reopened = false;

  /// 兼容管线（iDuanJu）：第一次恢复先用同一地址重开，再考虑换线/刷新。
  bool compat;

  void reset() {
    _attempts = 0;
    _refreshed = false;
    _reopened = false;
  }

  PlaybackRecoveryAction next(
    PlaybackPlan plan, {
    PlaybackFailureMode mode = PlaybackFailureMode.auto,
  }) {
    if (mode == PlaybackFailureMode.off || _attempts >= maxAttempts) {
      return PlaybackRecoveryAction.stop;
    }
    if (compat && !_reopened) {
      _reopened = true;
      _attempts++;
      return PlaybackRecoveryAction.reopen;
    }
    if (plan.hasAlternative) {
      _attempts++;
      return PlaybackRecoveryAction.alternative;
    }
    if (!_refreshed) {
      _attempts++;
      _refreshed = true;
      return PlaybackRecoveryAction.refresh;
    }
    return PlaybackRecoveryAction.stop;
  }
}

class PlaybackHealth {
  static const stallTimeout = Duration(seconds: 20);
  Duration? _position;
  DateTime? _lastProgress;

  void reset() {
    _position = null;
    _lastProgress = null;
  }

  bool stalled({
    required Duration position,
    required bool playing,
    required bool foreground,
    required DateTime now,
  }) {
    if (!playing || !foreground || position != _position) {
      _position = position;
      _lastProgress = now;
      return false;
    }
    _lastProgress ??= now;
    return now.difference(_lastProgress!) >= stallTimeout;
  }
}
