import 'dart:async';

import 'package:flutter/material.dart';


/// 播放画面单击/双击判定（各播放面共用同一口径）：
/// 所有播放面单击只显/隐菜单、画面不暂停（横屏全屏/小窗、
/// 竖屏、刷一刷、PC/平板、TV 点按一致，Jordan 2026-12-17
/// 定版）；暂停/继续走中心按钮、底栏或遥控 OK。双击保留
/// 既有动作（小窗进全屏、全屏中间暂停、两侧快进/快退），
/// 由调用方在 [onDoubleTap] 里分工。
///
/// 手动计时而不用 GestureDetector 的 onDoubleTap：单击回调要等
/// 双击窗口（300ms）过完才发，双击时取消待发的单击——不会出现
/// 「单击先翻转菜单/暂停、双击再翻回来」的闪烁。没有双击动作的
/// 表面（刷一刷、竖屏无全屏入口）关掉 [doubleTapEnabled]，
/// 单击立即生效不加延迟。
class PlayerTapGestureDetector extends StatefulWidget {
  const PlayerTapGestureDetector({
    super.key,
    required this.onSingleTap,
    this.onDoubleTap,
    this.onTapIntercept,
    this.isHolding,
    this.enabled = true,
    this.doubleTapEnabled = true,
    this.onLongPressStart,
    this.onLongPressMoveUpdate,
    this.onLongPressEnd,
    this.onLongPressCancel,
    this.child,
  });

  /// 单击（双击窗口过完确认不是双击后触发）：动作由调用方按形态定。
  final VoidCallback onSingleTap;

  /// 双击：参数为第二次点按位置与画面宽度，调用方按落点分工。
  final void Function(TapUpDetails details, double width)? onDoubleTap;

  /// 连击拦截（如双击快进的 streak 续点）：返回 true 表示本次
  /// 点按已被消费，不再走单击/双击判定。
  final bool Function(TapUpDetails details, double width)? onTapIntercept;

  /// 长按倍速进行中：第二指单击不误触显隐/暂停。
  final bool Function()? isHolding;

  /// false（锁屏等）时不接点按，且取消待发的单击。
  final bool enabled;

  /// false 时单击立即触发，不等双击窗口。
  final bool doubleTapEnabled;

  final GestureLongPressStartCallback? onLongPressStart;
  final GestureLongPressMoveUpdateCallback? onLongPressMoveUpdate;
  final GestureLongPressEndCallback? onLongPressEnd;
  final VoidCallback? onLongPressCancel;

  final Widget? child;

  @override
  State<PlayerTapGestureDetector> createState() =>
      _PlayerTapGestureDetectorState();
}

class _PlayerTapGestureDetectorState extends State<PlayerTapGestureDetector> {
  static const _doubleTapWindow = Duration(milliseconds: 300);
  Timer? _tapTimer;

  @override
  void didUpdateWidget(PlayerTapGestureDetector oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 锁定/禁用后待发的单击作废：锁屏只留解锁入口，
    // 不能让锁定前那一下在锁后翻转菜单。
    if (!widget.enabled) _cancelPending();
  }

  @override
  void dispose() {
    _tapTimer?.cancel();
    super.dispose();
  }

  void _cancelPending() {
    _tapTimer?.cancel();
    _tapTimer = null;
  }

  void _tapUp(TapUpDetails details, double width) {
    if (!widget.enabled) return;
    // 长按倍速中第二指点按：不触发单击，松手才恢复。
    if (widget.isHolding?.call() ?? false) return;
    if (widget.onTapIntercept?.call(details, width) ?? false) {
      _cancelPending();
      return;
    }
    if (!widget.doubleTapEnabled || widget.onDoubleTap == null) {
      widget.onSingleTap();
      return;
    }
    if (_tapTimer?.isActive ?? false) {
      _cancelPending();
      widget.onDoubleTap!(details, width);
      return;
    }
    _tapTimer = Timer(_doubleTapWindow, () {
      _tapTimer = null;
      if (mounted && widget.enabled) widget.onSingleTap();
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: widget.enabled
          ? (details) => _tapUp(details, constraints.maxWidth)
          : null,
      onLongPressStart: widget.enabled && widget.onLongPressStart != null
          ? (details) {
              // 长按开始取消待发单击：先点一下再按住倍速，
              // 那一下不能在长按中途触发单击。
              _cancelPending();
              widget.onLongPressStart!(details);
            }
          : null,
      onLongPressMoveUpdate: widget.enabled
          ? widget.onLongPressMoveUpdate
          : null,
      onLongPressEnd: widget.enabled ? widget.onLongPressEnd : null,
      onLongPressCancel: widget.enabled ? widget.onLongPressCancel : null,
      child: widget.child ?? const SizedBox.expand(),
    ),
  );
}

/// 屏幕中间播放/暂停按钮：菜单呼出时出现，是全屏暂停/继续
/// 入口（全屏单击只显/隐菜单，不冲突）。[light] 为 v3 白底黑图标口径。
class PlayerCenterPlayButton extends StatelessWidget {
  const PlayerCenterPlayButton({
    super.key,
    required this.paused,
    required this.onPressed,
    this.size = 72,
    this.light = false,
  });

  final bool paused;
  final VoidCallback? onPressed;
  final double size;
  final bool light;

  @override
  Widget build(BuildContext context) {
    final label = paused ? '播放' : '暂停';
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(
          paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
          size: size * .61,
        ),
        tooltip: label,
        color: light ? Colors.black : Colors.white.withValues(alpha: .92),
        style: IconButton.styleFrom(
          fixedSize: Size.square(size),
          padding: EdgeInsets.zero,
          backgroundColor: light
              ? Colors.white
              : Colors.black.withValues(alpha: .35),
          shape: const CircleBorder(),
          shadowColor: light ? const Color(0x40000000) : null,
          elevation: light ? 10 : 0,
        ),
      ),
    );
  }
}
