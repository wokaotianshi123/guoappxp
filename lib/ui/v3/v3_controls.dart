import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'squircle.dart';
import 'v3_tokens.dart';

/// 按压缩放 + 键盘/遥控焦点放大描边（移植自 tangguoapp V3Pressable）。
class V3Pressable extends StatefulWidget {
  const V3Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.focusRadius = 18,
    this.autofocus = false,
    this.onFocusChanged,
    this.revealOnly = false,
    this.focusNode,
  });
  final Widget child;
  final VoidCallback? onTap;
  final double focusRadius;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;
  final bool revealOnly;

  @override
  State<V3Pressable> createState() => _V3PressableState();
}

class _V3PressableState extends State<V3Pressable> {
  bool _down = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = V3Colors.of(context);
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (focused) {
        widget.onFocusChanged?.call(focused);
        if (!mounted) return;
        setState(() => _focused = focused);
        if (focused) {
          if (widget.revealOnly) {
            final box = context.findRenderObject();
            if (box is RenderBox && box.hasSize) {
              box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
            }
          } else {
            Scrollable.ensureVisible(
              context,
              alignment: 0.5,
              duration: V3.medium,
              curve: V3.ease,
            );
          }
        }
      },
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space ||
            key == LogicalKeyboardKey.numpadEnter) {
          widget.onTap?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: AnimatedScale(
          scale: _down ? 0.97 : (_focused ? V3.focusScale : 1),
          duration: V3.short,
          curve: V3.ease,
          child: AnimatedContainer(
            duration: V3.short,
            curve: V3.ease,
            decoration: ShapeDecoration(
              shape: SquircleBorder(
                radius: widget.focusRadius,
                side: _focused
                    ? BorderSide(
                        color: palette.focusRing,
                        width: V3.focusStroke,
                      )
                    : BorderSide.none,
              ),
              shadows: _focused
                  ? [
                      BoxShadow(
                        color: palette.focusRing.withValues(
                          alpha: V3.focusGlowAlpha * 0.55,
                        ),
                        blurRadius: 22,
                        offset: const Offset(0, 8),
                      ),
                    ]
                  : null,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 顶部圆形玻璃图标钮：黑 40% 圆底 + 白细描边 + 白图标。
class V3CircleButton extends StatelessWidget {
  const V3CircleButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.size = V3.headerCircleSize,
    this.focusNode,
  });
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  final double size;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final button = V3Pressable(
      focusNode: focusNode,
      focusRadius: 999,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: V3.circleButton,
          shape: BoxShape.circle,
          border: Border.all(color: V3.glassCardBorder),
        ),
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, size: size * 0.5, color: Colors.white),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// 播放控件双胶囊（移植自 tangguoapp player_controls.dart）：
/// 左胶囊 播放/上一集/下一集，右胶囊 选集/倍速/全屏。
class PlayerGlassCapsule extends StatelessWidget {
  const PlayerGlassCapsule({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => V3Glass(
    radius: V3.radiusPill,
    color: V3.glass,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    ),
  );
}

/// 胶囊内裸图标 / 顶栏黑色圆形钮。
class PlayerControlIcon extends StatelessWidget {
  const PlayerControlIcon({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 40,
    this.iconSize = 24,
    this.color,
    this.animated = false,
    this.circled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final Color? color;
  final bool animated;
  final bool circled;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    icon: animated
        ? AnimatedSwitcher(
            duration: V3.short,
            child: Icon(icon, key: ValueKey(icon)),
          )
        : Icon(icon),
    iconSize: iconSize,
    tooltip: label,
    color: color ?? Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
      backgroundColor: circled ? V3.circleButton : Colors.transparent,
      side: circled ? null : BorderSide.none,
      shape: circled
          ? const CircleBorder(side: BorderSide(color: V3.glassCardBorder))
          : null,
    ),
  );
}

/// 胶囊内文字钮（选集 / 倍速）。
class PlayerControlText extends StatelessWidget {
  const PlayerControlText({
    super.key,
    required this.text,
    required this.label,
    required this.onPressed,
    this.bold = false,
  });

  final String text;
  final String label;
  final VoidCallback? onPressed;
  final bool bold;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    button: true,
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: .6),
        textStyle: TextStyle(
          fontSize: 14,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      child: Text(text),
    ),
  );
}
