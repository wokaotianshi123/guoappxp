import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';

abstract final class Motion {
  static const short = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 250);
  static const long = Duration(milliseconds: 300);

  static const enter = Easing.emphasizedDecelerate;
  static const exit = Easing.emphasizedAccelerate;
  static const standard = Easing.standard;
  static const _quietMax = Duration(milliseconds: 120);

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// 玻璃底栏关闭 = 轻量动效模式：转场保留基本淡入，但去掉夸张位移，
  /// 其余动画时长压短，降低低端机上的合成开销。
  static bool quiet(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    return scope != null && !scope.glassDock;
  }

  static Duration of(BuildContext context, Duration duration) {
    if (reduced(context)) return Duration.zero;
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    if (scope != null && !scope.glassDock) {
      final scaled = Duration(
        microseconds: (duration.inMicroseconds * 0.35).round(),
      );
      return scaled > _quietMax ? _quietMax : scaled;
    }
    if (scope?.television ?? false) {
      return duration > short ? short : duration;
    }
    return duration;
  }
}

/// 子页面入栈：淡入 + 轻微放大，外加一层共享轴位移。
///
/// 为什么不是纯 Material 默认的「从右侧整页推入」：本应用大量页面是
/// 「发现 → 详情 → 播放」这种深栈，整页横推在窄屏上会让顶栏反复横移，
/// 观感比淡入 + 微缩放更跳。这里把横向位移压到 6%，只用来给出「层级」和
/// 方向感，主视觉仍是淡入，退栈时反向，不会出现方向不一致。
class _FadeScalePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadeScalePageTransitionsBuilder();

  @override
  Duration get transitionDuration => Motion.long;

  @override
  Duration get reverseTransitionDuration => Motion.medium;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final reduced = Motion.reduced(context);
    Widget transition() {
      if (reduced) return child;
      final enter = CurvedAnimation(
        parent: animation,
        curve: Motion.enter,
        reverseCurve: Motion.exit,
      );
      final leave = CurvedAnimation(
        parent: secondaryAnimation,
        curve: Motion.enter,
        reverseCurve: Motion.exit,
      );
      return SlideTransition(
        // 被盖住的旧页往左退 6%：给层级一点暗示，又不至于像整页横推。
        position: Tween(
          begin: Offset.zero,
          end: const Offset(-0.06, 0),
        ).animate(leave),
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0.06, 0),
            end: Offset.zero,
          ).animate(enter),
          child: FadeTransition(
            opacity: enter,
            child: ScaleTransition(
              scale: Tween(begin: 0.96, end: 1.0).animate(enter),
              child: child,
            ),
          ),
        ),
      );
    }

    if (defaultTargetPlatform != TargetPlatform.android || reduced) {
      return transition();
    }
    return _BackGesture(route: route, child: transition());
  }
}

class _BackGesture extends StatefulWidget {
  const _BackGesture({required this.route, required this.child});
  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_BackGesture> createState() => _BackGestureState();
}

class _BackGestureState extends State<_BackGesture>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _held = .9999;

  late final _progress = AnimationController(vsync: this);
  var _edge = SwipeEdge.left;
  var _active = false;
  var _committed = false;

  PageRoute<dynamic> get _route => widget.route;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _route.animation?.removeStatusListener(_opened);
    _progress.dispose();
    super.dispose();
  }

  bool get _canPop {
    final route = _route;
    final navigator = route.navigator;
    return navigator != null &&
        !navigator.userGestureInProgress &&
        route.isCurrent &&
        !route.isFirst &&
        !route.fullscreenDialog &&
        !route.willHandlePopInternally &&
        route.popDisposition != RoutePopDisposition.doNotPop;
  }

  void _opened(AnimationStatus status) {
    if (!status.isCompleted) return;
    _route.animation?.removeStatusListener(_opened);
    if (_active && !_committed) {
      _route.handleUpdateBackGestureProgress(progress: _held);
    }
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) return false;
    if (_active && !_committed) {
      _progress.value = backEvent.progress;
      return true;
    }
    if (!_canPop) return false;
    _route.navigator!.didStartUserGesture();
    final animation = _route.animation!;
    if (animation.isCompleted) {
      _route.handleUpdateBackGestureProgress(progress: _held);
    } else {
      animation.addStatusListener(_opened);
    }
    _active = true;
    _committed = false;
    setState(() => _edge = backEvent.swipeEdge);
    _progress.value = backEvent.progress;
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (_active && !_committed) _progress.value = backEvent.progress;
  }

  @override
  void handleCancelBackGesture() {
    if (!_active || _committed) return;
    _progress
        .animateTo(
          0,
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
        )
        .whenCompleteOrCancel(() {
          if (!mounted || !_active || _committed || _progress.value > 0) {
            return;
          }
          _route.animation?.removeStatusListener(_opened);
          _active = false;
          _route.handleCancelBackGesture();
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!_active || _committed) return;
    _route.animation?.removeStatusListener(_opened);
    _committed = true;
    final navigator = _route.navigator!;
    final animation = _route.animation!;
    navigator.pop();
    if (!animation.isAnimating) return navigator.didStopUserGesture();
    late final AnimationStatusListener closed;
    closed = (status) {
      if (status.isAnimating) return;
      animation.removeStatusListener(closed);
      navigator.didStopUserGesture();
    };
    animation.addStatusListener(closed);
  }

  @override
  Widget build(BuildContext context) => _BackGestureTransition(
    progress: _progress,
    edge: _edge,
    child: widget.child,
  );
}

class _BackGestureTransition extends AnimatedWidget {
  const _BackGestureTransition({
    required Animation<double> progress,
    required this.edge,
    required this.child,
  }) : super(listenable: progress);
  final SwipeEdge edge;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final progress = (listenable as Animation<double>).value;
    final width = MediaQuery.sizeOf(context).width;
    final shift = (width / 20 - 8) * progress;
    return Transform.translate(
      offset: Offset(edge == SwipeEdge.left ? shift : -shift, 0),
      child: Transform.scale(
        scale: 1 - 0.1 * progress,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(32 * progress),
          clipBehavior: progress > 0 ? Clip.antiAlias : Clip.none,
          child: child,
        ),
      ),
    );
  }
}

class _FadePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadePageTransitionsBuilder();

  @override
  Duration get transitionDuration => Motion.short;

  @override
  Duration get reverseTransitionDuration => Motion.short;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Motion.reduced(context)) return child;
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Motion.standard),
      child: child,
    );
  }
}

/// 轻量动效下的转场：只保留一次短淡入，平台差异（侧滑 / 缩放 / 位移）
/// 全部收掉，页面切换仍然有基本的方向感。
class _CalmPageTransitionsBuilder extends PageTransitionsBuilder {
  const _CalmPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 100);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 80);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Motion.reduced(context)) return child;
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Motion.standard),
      child: child,
    );
  }
}

PageTransitionsTheme pageTransitions({
  required bool television,
  bool quiet = false,
}) {
  if (quiet) {
    const fade = _CalmPageTransitionsBuilder();
    return const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: fade,
        TargetPlatform.iOS: fade,
        TargetPlatform.macOS: fade,
        TargetPlatform.windows: fade,
        TargetPlatform.linux: fade,
        TargetPlatform.fuchsia: fade,
      },
    );
  }
  if (television) {
    const fade = _FadePageTransitionsBuilder();
    return const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: fade,
        TargetPlatform.iOS: fade,
        TargetPlatform.macOS: fade,
        TargetPlatform.windows: fade,
        TargetPlatform.linux: fade,
        TargetPlatform.fuchsia: fade,
      },
    );
  }
  const scale = _FadeScalePageTransitionsBuilder();
  return PageTransitionsTheme(
    builders: {
      TargetPlatform.android: scale,
      TargetPlatform.iOS: const CupertinoPageTransitionsBuilder(),
      TargetPlatform.macOS: const CupertinoPageTransitionsBuilder(),
      TargetPlatform.windows: scale,
      TargetPlatform.linux: scale,
      TargetPlatform.fuchsia: scale,
    },
  );
}

Route<T> fadeRoute<T>(WidgetBuilder builder, {RouteSettings? settings}) =>
    PageRouteBuilder<T>(
      settings: settings,
      transitionDuration: Motion.medium,
      reverseTransitionDuration: Motion.short,
      pageBuilder: (context, _, _) => builder(context),
      transitionsBuilder: (context, animation, _, child) =>
          Motion.reduced(context)
          ? child
          : FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Motion.standard,
              ),
              child: child,
            ),
    );
