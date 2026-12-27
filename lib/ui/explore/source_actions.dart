import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../search/search_page.dart';
import '../source_hub/source_hub_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  final sources = store.sources;
  // 站源菜单跟随「分组优化」里的分组：用户改过归属 / 名称就按自定义分组显示，
  // 没改过的源按来源类型分段（小果模块 / XBPQ / JS / PY / 订阅源）。
  // 只有一个分组时不画分段标题，保持原来的扁平外观。
  final sections = [
    for (final group in store.sourceLayout.groups(sources))
      SourceGroup(group.key, group.name, group.sources),
  ];
  final grouped =
      sections.length > 1 ||
      sources.any((source) => SourceSite.isCustomId(source.id));
  final value = await showChoicePanel<String>(
    context: anchor,
    title: '全部站源',
    options: [
      for (final source in sources) ChoiceOption(source.id, source.name),
    ],
    groups: grouped
        ? [
            for (final section in sections)
              ChoiceGroup(section.id, section.name, [
                for (final source in section.sources)
                  ChoiceOption(source.id, source.name),
              ]),
          ]
        : null,
    selected: store.source,
    grid: ChoiceGrid.sources,
    // 桌面 / 电视上让「全部站源 xx个」与「分组优化」保持同一行。
    inlineActions: true,
    // 右上角只留「源管理」；分组优化和四类源的安装入口均已收进
    // 「我的 › 源管理」，站源菜单不再堆一排快捷按钮。
    actions: [
      if (store.profile.admin)
        (
          label: '源管理',
          icon: Icons.source_outlined,
          onPressed: () => openPage<void>(
            anchor,
            (_) => SourceHubPage(store: store, initialTab: 1),
          ),
        ),
    ],
  );
  if (value == null || value == store.source) return;
  try {
    await store.setSource(value);
  } catch (_) {
    if (!anchor.mounted) return;
    ScaffoldMessenger.maybeOf(
      anchor,
    )?.showSnackBar(const SnackBar(content: Text('未能切换站源，请重试')));
  }
}

Future<void> openSearch(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  String query = '',
}) => openPage<void>(
  context,
  (_) => SearchPage(store: store, source: source, query: query),
);
