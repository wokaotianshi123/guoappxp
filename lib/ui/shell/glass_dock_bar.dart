import 'dart:io';

import 'package:flutter/material.dart';

import '../theme/motion.dart';
import 'dock_glass.dart';
import 'dock_motion.dart';

/// 玻璃底栏：把 [DockGlass] 的折射着色器真正挂到导航栏上。
///
/// 底栏用固定等分布局（每格宽度 = 栏宽 / 标签数），因此选中块的位置可以
/// 直接算出来，不需要给每个标签挂 GlobalKey 去量 rect；[DockMotion] 负责
/// 位置与「抬起」的弹簧动画，鼠标悬停 / 手指按下时镜头跟着抬起。
///
/// 没有着色器、系统开了「减少动画」或高对比度模式时，[DockGlass] 自己会退回
/// 磨砂 + 纯色表面，这里不用再分支。
class GlassDockBar extends StatefulWidget {
  const GlassDockBar({
    super.key,
    required this.count,
    required this.selected,
    required this.height,
    required this.onSelect,
    required this.builder,
  });

  /// 标签数量（至少 2，否则没有可动画的位移）。
  final int count;
  final int selected;
  final double height;
  final ValueChanged<int> onSelect;

  /// 每一格的图标 + 文字；[selected] 用于上色，[lifted] 表示这一格正被抬起。
  final Widget Function(int index, bool selected, bool lifted) builder;

  @override
  State<GlassDockBar> createState() => _GlassDockBarState();
}

class _GlassDockBarState extends State<GlassDockBar>
    with SingleTickerProviderStateMixin {
  late final _motion = DockMotion(this, widget.selected);
  var _hover = -1;
  var _pointer = Offset.zero;
  var _pressed = false;
  var _width = 0.0;

  @override
  void didUpdateWidget(covariant GlassDockBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.count != widget.count) {
      _motion.jump(widget.selected);
    } else if (oldWidget.selected != widget.selected) {
      _motion.move(widget.selected.toDouble(), held: false);
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  double get _pitch => _width / widget.count;

  Rect _slot(int index) =>
      Rect.fromLTWH(index * _pitch, 0, _pitch, widget.height);

  void _lift(bool held) {
    _pressed = held;
    _motion.move(widget.selected.toDouble(), held: held || _hover >= 0);
    setState(() {});
  }

  void _pointerAt(Offset local) {
    final next = (_width <= 0 ? 0 : local.dx / _pitch).floor().clamp(
      0,
      widget.count - 1,
    );
    if (next == _hover && (_pointer - local).distanceSquared < 4) return;
    setState(() {
      _hover = next;
      _pointer = local;
    });
  }

  void _leave() {
    if (_hover < 0 && !_pressed) return;
    setState(() => _hover = -1);
    if (!_pressed) _motion.move(widget.selected.toDouble(), held: false);
  }

  @override
  Widget build(BuildContext context) {
    final slots = <Widget>[];
    for (var index = 0; index < widget.count; index++) {
      final selected = index == widget.selected;
      slots.add(
        Expanded(
          child: _DockSlot(
            key: ValueKey('dock-slot-$index'),
            selected: selected,
            lifted: index == _hover || (selected && _pressed),
            onTap: () => widget.onSelect(index),
            onPress: _lift,
            child: widget.builder(
              index,
              selected,
              index == _hover || (selected && _pressed),
            ),
          ),
        ),
      );
    }
    final content = Row(children: slots);
    return LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth;
        if (_width <= 0) {
          return SizedBox(height: widget.height + 8, child: content);
        }
        return ListenableBuilder(
          listenable: _motion,
          builder: (context, _) {
            final position = _motion.position.clamp(
              0.0,
              (widget.count - 1).toDouble(),
            );
            final lift = _motion.lift.clamp(0.0, 1.0);
            final selection = Rect.fromLTWH(
              position * _pitch,
              0,
              _pitch,
              widget.height,
            );
            // 镜头落在抬起的那一格：优先鼠标悬停，其次按下时的选中格。
            final lensIndex = _hover >= 0 ? _hover : widget.selected;
            final lens = _slot(lensIndex);
            return Semantics(
              container: true,
              child: Padding(
                // DockGlass 的折射要在边缘留出一点血，否则描边会被裁掉。
                // 上下各 4：内容高 64、中心落在 36，和高度 72 的 Material
                // NavigationBar 目的地垂直中心对齐，不因底部血位整体上移。
                padding: const EdgeInsets.fromLTRB(
                  DockGlass.bleed,
                  4,
                  DockGlass.bleed,
                  4,
                ),
                child: SizedBox(
                  height: widget.height,
                  child: MouseRegion(
                    onHover: (event) => _pointerAt(event.localPosition),
                    onExit: (_) => _leave(),
                    child: DockGlass(
                      selection: selection,
                      focusOffset: lens.center - selection.center,
                      lens: lens,
                      lift: lift,
                      touch: _pointer,
                      child: content,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 一格可点的底栏项：负责手势与按下态，不参与视觉（视觉交给 DockGlass）。
class _DockSlot extends StatefulWidget {
  const _DockSlot({
    super.key,
    required this.selected,
    required this.lifted,
    required this.onTap,
    required this.onPress,
    required this.child,
  });

  final bool selected;
  final bool lifted;
  final VoidCallback onTap;
  final ValueChanged<bool> onPress;
  final Widget child;

  @override
  State<_DockSlot> createState() => _DockSlotState();
}

class _DockSlotState extends State<_DockSlot> {
  void _setPressed(bool value) {
    if (!mounted) return;
    widget.onPress(value);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: widget.selected,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      child: MouseRegion(cursor: SystemMouseCursors.click, child: widget.child),
    ),
  );
}

/// 底栏里的一个图标 + 文字，按主题上色。
class GlassDockItem extends StatelessWidget {
  const GlassDockItem({
    super.key,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.lifted,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final bool lifted;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tint = selected ? colors.primary : colors.onSurfaceVariant;
    final duration = Motion.reduced(context)
        ? Duration.zero
        : const Duration(milliseconds: 140);
    return Center(
      child: AnimatedContainer(
        duration: duration,
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, lifted ? -1.5 : 0, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(selected ? selectedIcon : icon, size: 24, color: tint),
            const SizedBox(height: 2),
            AnimatedDefaultTextStyle(
              duration: duration,
              style: TextStyle(
                fontSize: 11,
                height: 1.1,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: tint,
              ),
              child: Text(label, maxLines: 1, overflow: TextOverflow.clip),
            ),
          ],
        ),
      ),
    );
  }
}

/// 玻璃底栏当前是否可用：着色器只在移动端 / 桌面端生效，电视端与
/// 系统级「减少动画」下退回普通底栏更稳（那里重点是焦点环，不是折射）。
bool glassDockSupported({required bool television}) =>
    !television &&
    (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isLinux);
