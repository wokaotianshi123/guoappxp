// 全局默认的跳过片头片尾（#344 的兜底值）。
//
// 播放页里那套是「按剧独立记忆」；这里是没有单独设置过的剧沿用的默认值，
// 让用户在 我的 › 播放 里就能看到并调整，不用先开一集剧才有入口。
import 'package:flutter/material.dart';

import '../../drama_skip_range.dart';
import '../app_scope.dart';
import 'settings_rows.dart';

/// 滑块上限：片头片尾 3 分钟已经远超常见长度，再长用播放页的「取当前进度」。
const _skipSliderMax = 180.0;

class SkipDefaultSettings extends StatelessWidget {
  const SkipDefaultSettings({
    super.key,
    required this.range,
    required this.onCommit,
  });

  final DramaSkipRange range;
  final Future<void> Function(DramaSkipRange) onCommit;

  static const _presetSeconds = [0, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180];

  static Map<int, String> _options(int current) {
    final values = {..._presetSeconds, current}.toList()..sort();
    return {for (final value in values) value: _label(value)};
  }

  static String _label(int seconds) {
    if (seconds <= 0) return '不跳过';
    if (seconds % 60 == 0) return '${seconds ~/ 60} 分钟';
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return minutes > 0 ? '$minutes 分 $rest 秒' : '$rest 秒';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // 电视遥控器的上下键会被 Slider 吞掉，导致焦点卡在片头/片尾滑块里。
    // TV 使用与「默认倍速」相同的离散选项，遥控器可以直接上下移动和确认。
    final television = AppScope.of(context).television;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 8,
          children: [
            Icon(Icons.skip_next_rounded, size: 19, color: colors.primary),
            Expanded(child: Text('跳过片头片尾', style: theme.textTheme.titleSmall)),
            if (!range.isEmpty)
              TextButton(
                onPressed: () => onCommit(DramaSkipRange.none),
                child: const Text('清除'),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 4),
          child: Text(
            '没单独设置过的剧按这里的秒数自动跳过；在播放页 › 设置 里可以给某一部剧单独设区间',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        if (television) ...[
          ValueTile<int>(
            title: '片头',
            subtitle: '默认跳过片头的秒数',
            options: _options(range.introSeconds),
            value: range.introSeconds,
            onChanged: (seconds) {
              onCommit(range.copyWith(introSeconds: seconds));
            },
          ),
          ValueTile<int>(
            title: '片尾',
            subtitle: '默认跳过片尾的秒数',
            options: _options(range.outroSeconds),
            value: range.outroSeconds,
            onChanged: (seconds) {
              onCommit(range.copyWith(outroSeconds: seconds));
            },
          ),
        ] else ...[
          _SkipSlider(
            key: const ValueKey('skip-default-intro'),
            title: '片头',
            seconds: range.introSeconds,
            onCommit: (seconds) =>
                onCommit(range.copyWith(introSeconds: seconds)),
          ),
          _SkipSlider(
            key: const ValueKey('skip-default-outro'),
            title: '片尾',
            seconds: range.outroSeconds,
            onCommit: (seconds) =>
                onCommit(range.copyWith(outroSeconds: seconds)),
          ),
        ],
      ],
    );
  }
}

class _SkipSlider extends StatefulWidget {
  const _SkipSlider({
    super.key,
    required this.title,
    required this.seconds,
    required this.onCommit,
  });

  final String title;
  final int seconds;
  final Future<void> Function(int) onCommit;

  @override
  State<_SkipSlider> createState() => _SkipSliderState();
}

class _SkipSliderState extends State<_SkipSlider> {
  double? _preview;
  int _revision = 0;

  void _show(double value) {
    _revision++;
    setState(() => _preview = value.roundToDouble());
  }

  Future<void> _commit(double value) async {
    _show(value);
    final revision = _revision;
    try {
      await widget.onCommit(_preview!.round());
    } finally {
      if (mounted && revision == _revision) setState(() => _preview = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final seconds = _preview?.round() ?? widget.seconds;
    return Row(
      children: [
        SizedBox(width: 40, child: Text(widget.title)),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 5,
              inactiveTrackColor: colors.outlineVariant,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
            ),
            child: Semantics(
              label: '默认${widget.title}',
              child: MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(navigationMode: NavigationMode.directional),
                child: Slider(
                  min: 0,
                  max: _skipSliderMax,
                  divisions: _skipSliderMax.round(),
                  value: seconds.clamp(0, _skipSliderMax.round()).toDouble(),
                  semanticFormatterCallback: (value) =>
                      value.round() == 0 ? '不跳过' : '${value.round()} 秒',
                  onChanged: _show,
                  onChangeEnd: _commit,
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          width: 48,
          child: Text(
            seconds <= 0 ? '不跳过' : '${seconds}s',
            textAlign: TextAlign.end,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: seconds <= 0 ? colors.onSurfaceVariant : colors.primary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
