import 'dart:async';

import 'package:flutter/material.dart';

import '../../playback_preferences.dart';
import '../widgets/focus_ring.dart';

/// 自定义倍速滑杆：预设档之外任意调（0.25–4.0，0.01 微调，
/// 如 1.03；滑杆细调 + 两侧 ±0.01 步进钮 + 数值显示）。
/// 拖动只改本地显示，松手才真正 setSpeed 并落盘，避免拖动中
/// 反复写偏好/改播放速率；两侧 ± 钮点按即生效（TV/桌面也好用）。
class CustomSpeedSlider extends StatefulWidget {
  const CustomSpeedSlider({
    super.key,
    required this.speed,
    required this.onSelected,
    this.dark = false,
    this.compact = false,
  });

  final double speed;
  final Future<void> Function(double speed) onSelected;

  /// 深色浮层（横屏/桌面倍速面板）上文字图标用白色。
  final bool dark;

  /// 窄卡（手机设置横排半宽）：省「自定义」标签、步进钮收窄。
  final bool compact;

  @override
  State<CustomSpeedSlider> createState() => _CustomSpeedSliderState();
}

class _CustomSpeedSliderState extends State<CustomSpeedSlider> {
  late double _value = clampCustomSpeed(widget.speed);

  /// 已发出、等父级落盘后回显的值。快速连点 ± 时先到的回显
  /// 不能把本地已继续累加的值打回去，否则丢步进。
  final _pendingEchoes = <double>[];

  @override
  void didUpdateWidget(CustomSpeedSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speed == widget.speed) return;
    final speed = clampCustomSpeed(widget.speed);
    if (_pendingEchoes.remove(speed)) return;
    _value = speed;
  }

  void _apply(double value) {
    final speed = clampCustomSpeed(value);
    setState(() => _value = speed);
    _pendingEchoes.add(speed);
    if (_pendingEchoes.length > 8) _pendingEchoes.removeAt(0);
    unawaited(
      widget
          .onSelected(speed)
          .then(
            // 成功不移除：回显可能在 Future 完成之后才重建到这里，
            // 靠 didUpdateWidget 认领；失败才撤销。
            (_) {},
            onError: (Object _) {
              _pendingEchoes.remove(speed);
              // 落盘失败且本地没再改动时回到父级的真实值，
              // 不能让滑杆停在一个没生效的倍速上。
              if (mounted && _value == speed) {
                setState(() => _value = clampCustomSpeed(widget.speed));
              }
            },
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.dark
        ? Colors.white
        : Theme.of(context).colorScheme.onSurface;
    return Row(
      children: [
        if (!widget.compact)
          Text('自定义', style: TextStyle(fontSize: 13, color: color)),
        FocusRing(
          radius: 999,
          child: IconButton(
            icon: const Icon(Icons.remove_rounded, size: 18),
            // 到极限只变灰、不禁用：禁用会让正停在按钮上的遥控
            // 焦点被系统收走（焦点环消失、不知停在哪）。保持可
            // 聚焦，点按无动作，用户可继续方向键离开。
            color: _value <= customSpeedMin
                ? color.withValues(alpha: .35)
                : color,
            tooltip: '减小倍速',
            visualDensity: VisualDensity.compact,
            padding: widget.compact ? EdgeInsets.zero : null,
            constraints: widget.compact
                ? const BoxConstraints.tightFor(width: 30, height: 36)
                : null,
            onPressed: () {
              if (_value > customSpeedMin) {
                _apply(_value - customSpeedStep);
              }
            },
          ),
        ),
        Expanded(
          child: FocusRing(
            radius: 12,
            scale: 1,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(navigationMode: NavigationMode.directional),
              child: Slider(
                value: _value,
                min: customSpeedMin,
                max: customSpeedMax,
                divisions: ((customSpeedMax - customSpeedMin) / customSpeedStep)
                    .round(),
                label: speedLabel(_value),
                onChanged: (value) =>
                    setState(() => _value = clampCustomSpeed(value)),
                onChangeEnd: _apply,
              ),
            ),
          ),
        ),
        FocusRing(
          radius: 999,
          child: IconButton(
            icon: const Icon(Icons.add_rounded, size: 18),
            color: _value >= customSpeedMax
                ? color.withValues(alpha: .35)
                : color,
            tooltip: '增大倍速',
            visualDensity: VisualDensity.compact,
            padding: widget.compact ? EdgeInsets.zero : null,
            constraints: widget.compact
                ? const BoxConstraints.tightFor(width: 30, height: 36)
                : null,
            onPressed: () {
              if (_value < customSpeedMax) {
                _apply(_value + customSpeedStep);
              }
            },
          ),
        ),
        SizedBox(
          width: widget.compact ? 40 : 48,
          child: Text(
            speedLabel(_value),
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
