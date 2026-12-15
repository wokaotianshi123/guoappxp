import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../settings/js_sandbox_page.dart';
import '../settings/py_sandbox_page.dart';
import '../settings/source_manager_page.dart';
import '../settings/sources_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  final sources = store.sources;
  // 站源菜单跟随「站源管理」里的分组：用户改过归属 / 名称就按自定义分组显示，
  // 没改过的源仍按类目自动分段（短剧类 / 视频类 / 黄果类 / 成人类 / 其他站源）。
  // 只有一个分组时不画分段标题，保持原来的扁平外观；有自定义XBPQ 时仍标出来。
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
    // 右上角入口：模块装的源去「自定义模块」管，自己加的源去「自定义XBPQ」管，
    // 脚本源（含内置 hongguo.js）去「JS 沙箱」管。JS 沙箱人人可用，不跟管理员权限挂钩。
    actions: [
      if (store.profile.admin) ...[
        (
          label: '管理站源',
          icon: Icons.account_tree_outlined,
          onPressed: () =>
              openPage<void>(anchor, (_) => SourceManagerPage(store: store)),
        ),
        (
          label: '管理模块项',
          icon: Icons.extension_outlined,
          onPressed: () =>
              openPage<void>(anchor, (_) => ModulesPage(store: store)),
        ),
        (
          label: '管理XBPQ',
          icon: Icons.dns_outlined,
          onPressed: () =>
              openPage<void>(anchor, (_) => SourcesPage(store: store)),
        ),
      ],
      (
        label: '管理JS源',
        icon: Icons.javascript_rounded,
        onPressed: () =>
            openPage<void>(anchor, (_) => JsSandboxPage(store: store)),
      ),
      (
        label: '管理PY源',
        icon: Icons.terminal,
        onPressed: () =>
            openPage<void>(anchor, (_) => PySandboxPage(store: store)),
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
