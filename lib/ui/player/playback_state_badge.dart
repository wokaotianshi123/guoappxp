import 'package:flutter/material.dart';

import '../v3/v3_tokens.dart';

/// 画质/线路列表里一项与真实播放状态的关系。
///
/// [selected] 是用户已选（画质偏好档位 / 记住的线路），[playing] 是
/// 实际在播（当前播放计划的档位 / 当前会话线路且已就绪）。回退时
/// 两者可以落在不同项上，必须分开标，不能拿已选冒充在播。
enum PlaybackMark { none, selected, playing }

/// 画质项标记：[option] 为档位（0=自动），[selected] 为已选档位，
/// [actual] 为实际在播档位（0=未知/未就绪，此时不标任何在播）。
///
/// 自动档本身不是实际档位：已选自动、实际 720P 时，自动项标已选、
/// 720P 项标在播；已选与实际同档时只标在播（选中底色已表达已选）。
PlaybackMark qualityMark({
  required int option,
  required int selected,
  required int actual,
}) {
  if (actual > 0 && option == actual) return PlaybackMark.playing;
  if (option == selected) {
    // 已选档与实际同档已在上面标在播；实际未知时也不造在播徽标，
    // 已选由选中底色表达，这里不重复标。
    return actual > 0 ? PlaybackMark.selected : PlaybackMark.none;
  }
  return PlaybackMark.none;
}

/// 线路项标记：[selectedId] 为记住/已选线路，[playingId] 为实际在播
/// 线路（会话未就绪时传空，不标在播）。同线时只标在播。
PlaybackMark lineMark({
  required String id,
  required String? selectedId,
  required String? playingId,
}) {
  if (playingId != null && playingId.isNotEmpty && id == playingId) {
    return PlaybackMark.playing;
  }
  if (selectedId != null &&
      selectedId.isNotEmpty &&
      id == selectedId &&
      playingId != null &&
      playingId.isNotEmpty) {
    return PlaybackMark.selected;
  }
  return PlaybackMark.none;
}

/// 「在播」/「已选」小徽标。在播用均衡器图标+实心强调，已选为描边
/// 弱强调，两者在回退时一眼可分。[onLight] 用于白底选中胶囊上。
class PlaybackMarkBadge extends StatelessWidget {
  const PlaybackMarkBadge({super.key, required this.mark, this.onLight = false});

  final PlaybackMark mark;
  final bool onLight;

  @override
  Widget build(BuildContext context) {
    if (mark == PlaybackMark.none) return const SizedBox.shrink();
    final playing = mark == PlaybackMark.playing;
    final palette = V3Colors.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final foreground = onLight
        ? palette.onPillWhite
        : playing
        ? palette.textPrimary
        : palette.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: playing
            ? onLight
                  ? Colors.black.withValues(alpha: .08)
                  : accent.withValues(alpha: .22)
            : Colors.transparent,
        border: Border.all(
          color: onLight
              ? Colors.black.withValues(alpha: .24)
              : V3.glassCardBorder,
        ),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 3,
        children: [
          if (playing)
            Icon(Icons.equalizer_rounded, size: 11, color: foreground),
          Text(
            playing ? '在播' : '已选',
            style: TextStyle(
              fontSize: 10,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

/// 供无障碍标签拼接的标记文案（无标记返回空串）。
String playbackMarkLabel(PlaybackMark mark) => switch (mark) {
  PlaybackMark.playing => '实际在播',
  PlaybackMark.selected => '已选，未在播',
  PlaybackMark.none => '',
};
