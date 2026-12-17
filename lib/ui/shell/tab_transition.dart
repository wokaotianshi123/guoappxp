import 'package:flutter/material.dart';

import '../theme/motion.dart';

/// 标签页之间的转场。
///
/// 为什么不能沿用「给每个孩子套一层 AnimatedOpacity」：`IndexedStack` 的
/// `RenderIndexedStack` 只绘制 index 指向的那一个孩子，旧页在动画开始前就
/// 已经不再绘制，所以那种写法看到的永远是硬切。
///
/// 这里的做法分两段：
///  - **稳态**（没在动画）：直接用 [IndexedStack]。离屏页仍然参与布局、
///    保留滚动位置与状态，但不绘制 / 不命中 / 不进语义树，`find` 也会跳过它；
///  - **切换中**：换成普通 [Stack] 同时画旧页与新页，旧页淡出并朝切换方向
///    退一点，新页淡入并从反方向推进来。旧页在这一段时间里被
///    [ExcludeFocus] / [IgnorePointer] / [ExcludeSemantics] 隔离，避免看不见
///    的按钮被点到或读屏读出两套内容。
///
/// 动画一结束就回到稳态，因此外部看到的行为与原来的 [IndexedStack] 一致。
class TabTransition extends StatefulWidget {
  const TabTransition({
    super.key,
    required this.index,
    required this.children,
    this.duration = Motion.medium,
  });

  /// 当前标签在 [children] 里的下标。
  final int index;
  final List<Widget> children;
  final Duration duration;

  @override
  State<TabTransition> createState() => _TabTransitionState();
}

class _TabTransitionState extends State<TabTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  )..addStatusListener(_settled);

  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.enter,
    reverseCurve: Motion.exit,
  );

  /// 正在淡出的那一页；null 表示稳态。
  int? _leaving;

  /// 切换方向：+1 表示往右切（新页从右侧进来），-1 往左。
  var _direction = 1;

  void _settled(AnimationStatus status) {
    if (status != AnimationStatus.completed || _leaving == null) return;
    setState(() => _leaving = null);
  }

  @override
  void didUpdateWidget(covariant TabTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    final duration = Motion.of(context, widget.duration);
    _controller.duration = duration;
    if (oldWidget.index == widget.index) return;
    if (duration == Duration.zero) {
      _leaving = null;
      return;
    }
    setState(() {
      _leaving = oldWidget.index;
      _direction = widget.index >= oldWidget.index ? 1 : -1;
    });
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final leaving = _leaving;
    if (leaving == null || Motion.reduced(context)) {
      return IndexedStack(index: widget.index, children: widget.children);
    }
    return AnimatedBuilder(
      animation: _curve,
      builder: (context, _) {
        final progress = _curve.value;
        // 位移取固定逻辑像素：这里没有 LayoutBuilder，按比例算需要额外
        // 一层测量；24px 足够看出方向，又不会夸张到像整页翻书。
        final travel = Motion.quiet(context) ? 0.0 : 24.0;
        return Stack(
          fit: StackFit.expand,
          children: [
            for (var index = 0; index < widget.children.length; index++)
              if (index == widget.index)
                _incoming(
                  widget.children[index],
                  opacity: progress,
                  shift: _direction * travel * (1 - progress),
                )
              else if (index == leaving)
                _outgoing(
                  widget.children[index],
                  opacity: 1 - progress,
                  shift: -_direction * travel * progress,
                )
              else
                // 其余标签这一段既不画也不参与命中；用 Offstage 而不是
                // 直接从 children 里删掉，状态和滚动位置才不会丢。
                Offstage(child: widget.children[index]),
          ],
        );
      },
    );
  }

  Widget _incoming(
    Widget child, {
    required double opacity,
    required double shift,
  }) => Opacity(
    opacity: opacity.clamp(0.0, 1.0),
    child: Transform.translate(offset: Offset(shift, 0), child: child),
  );

  Widget _outgoing(
    Widget child, {
    required double opacity,
    required double shift,
  }) => ExcludeFocus(
    child: ExcludeSemantics(
      child: IgnorePointer(
        child: Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.translate(offset: Offset(shift, 0), child: child),
        ),
      ),
    ),
  );
}
