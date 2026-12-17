import 'package:flutter/material.dart';

import 'focus_ring.dart';

/// 分组优化里的可折叠分组标题。
///
/// 手机 / 平板点整行展开收起，电视端整行是一个焦点站点，按确定键切换；
/// 右侧整组开关不长在焦点链上（[ExcludeFocus]），遥控器用「分组管理」
/// 里的整组显示 / 隐藏，避免在标题行里再塞一个难遍历的焦点。
class SourceGroupHeader extends StatelessWidget {
  const SourceGroupHeader({
    super.key,
    required this.name,
    required this.count,
    required this.collapsed,
    this.onToggleCollapsed,
    this.value,
    this.onToggle,
    this.detail = '',
  });
  final String name;
  final int count;
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;

  /// 整组开关的当前值；null 表示这一组不支持整组开关（如「无效站源」）。
  final bool? value;
  final ValueChanged<bool>? onToggle;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final heading = theme.textTheme.titleMedium?.copyWith(
      fontSize: 17,
      fontWeight: FontWeight.w700,
    );
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        minTileHeight: 62,
        contentPadding: const EdgeInsets.fromLTRB(14, 2, 12, 2),
        leading: Icon(
          collapsed ? Icons.chevron_right_rounded : Icons.expand_more_rounded,
          color: colors.onSurfaceVariant,
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: heading,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '$count',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSecondaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        subtitle: detail.isEmpty
            ? null
            : Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
        trailing: value == null
            ? null
            : ExcludeFocus(
                child: Switch(value: value!, onChanged: onToggle),
              ),
        onTap: onToggleCollapsed,
      ),
    );
  }
}
