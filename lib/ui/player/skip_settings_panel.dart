// 按剧独立记忆的跳过片头片尾设置面板（#344，从 guoappxpx 精简移植）。
// 完整版含进度条区间刻度与长按连发，这里保留核心价值：区间设置 + 一键取当前进度。
import 'package:flutter/material.dart';

import '../../drama_skip_range.dart';
import '../../playback_session.dart';

class SkipSettingsPanel extends StatelessWidget {
  const SkipSettingsPanel({super.key, required this.session});

  final PlaybackSession session;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
    final range = session.skipRange;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.skip_next_rounded, size: 18, color: colors.primary),
            const SizedBox(width: 6),
            Text('跳过片头片尾', style: label),
            const Spacer(),
            if (!range.isEmpty)
              TextButton(
                onPressed: () => session.clearSkipRange(),
                child: const Text('清除'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        _SkipRow(
          title: '片头',
          seconds: range.introSeconds,
          subtitle: '从开头跳过的秒数，0 表示不跳过',
          onChanged: (seconds) =>
              session.setSkipRange(range.copyWith(introSeconds: seconds)),
          onCapture: () {
            final seconds = session.captureIntroSeconds();
            session.setSkipRange(range.copyWith(introSeconds: seconds));
          },
        ),
        const SizedBox(height: 8),
        _SkipRow(
          title: '片尾',
          seconds: range.outroSeconds,
          subtitle: '距结尾多少秒开始跳过，0 表示不跳过',
          onChanged: (seconds) =>
              session.setSkipRange(range.copyWith(outroSeconds: seconds)),
          onCapture: () {
            final seconds = session.captureOutroSeconds();
            if (seconds != null) {
              session.setSkipRange(range.copyWith(outroSeconds: seconds));
            }
          },
        ),
      ],
    );
  }
}

class _SkipRow extends StatelessWidget {
  const _SkipRow({
    required this.title,
    required this.seconds,
    required this.subtitle,
    required this.onChanged,
    required this.onCapture,
  });

  final String title;
  final int seconds;
  final String subtitle;
  final ValueChanged<int> onChanged;
  final VoidCallback onCapture;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 44, child: Text(title)),
        Expanded(
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(navigationMode: NavigationMode.directional),
            child: Slider(
              value: seconds.clamp(0, dramaSkipMaxSeconds).toDouble(),
              min: 0,
              max: dramaSkipMaxSeconds.toDouble(),
              divisions: dramaSkipMaxSeconds ~/ 5,
              label: '${seconds}s',
              onChanged: (value) => onChanged(value.round()),
            ),
          ),
        ),
        Text('${seconds}s'),
        IconButton(
          tooltip: '设为当前进度',
          icon: const Icon(Icons.my_location_rounded, size: 18),
          onPressed: onCapture,
        ),
      ],
    );
  }
}
