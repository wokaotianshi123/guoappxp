import 'package:flutter/material.dart';

import '../../music/music_models.dart';

/// 音质选择弹窗。播放页和下载入口共用；选项按落雪音质从高到低排列。
Future<String?> showMusicQualityPicker(
  BuildContext context, {
  required String title,
  required String current,
  required List<String> options,
}) {
  final values = [
    for (final quality in musicQualityOrder.reversed)
      if (options.contains(quality) || quality == current) quality,
    for (final quality in options)
      if (!musicQualityOrder.contains(quality)) quality,
  ];
  return showDialog<String>(
    context: context,
    builder: (dialogContext) {
      final colors = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final quality in values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  quality == current
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: quality == current ? colors.primary : null,
                ),
                title: Text(musicQualityLabel(quality)),
                onTap: () => Navigator.pop(dialogContext, quality),
              ),
            const SizedBox(height: 6),
            Text(
              '音源不支持时会自动降到可用音质',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      );
    },
  );
}
