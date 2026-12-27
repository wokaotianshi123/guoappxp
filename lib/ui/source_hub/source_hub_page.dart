import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../settings/source_manager_page.dart';
import '../widgets/bar_button.dart';
import 'backup_tab.dart';
import 'installed_tab.dart';
import 'local_tab.dart';
import 'online_tab.dart';

const _sourceHubSections = <(String, IconData)>[
  ('在线仓库和订阅', Icons.cloud_download_outlined),
  ('已安装', Icons.inventory_2_outlined),
  ('本地加载', Icons.folder_open_rounded),
  ('备份与恢复', Icons.archive_outlined),
  ('分组优化', Icons.account_tree_outlined),
];

/// 「我的 › 源管理」：把 XBPQ、小果模块、JS / PY 沙箱源与订阅统一到一处。
///
/// 四个二级页分别对应：在线仓库和订阅、已安装、本地加载、备份与恢复。
/// 原先分散在「分组优化 / 自定义模块 / 自定义XBPQ / JS 沙箱 / PY 沙箱」
/// 的入口全部收拢到这里。
class SourceHubPage extends StatefulWidget {
  const SourceHubPage({super.key, required this.store, this.initialTab = 0});
  final LocalStore store;
  final int initialTab;

  @override
  State<SourceHubPage> createState() => _SourceHubPageState();
}

class _SourceHubPageState extends State<SourceHubPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: _sourceHubSections.length,
    vsync: this,
    initialIndex: widget.initialTab,
  );

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _pickSection() async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxHeight: 520),
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      builder: (sheet) {
        final colors = Theme.of(sheet).colorScheme;
        final text = Theme.of(sheet).textTheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '全部页签',
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '${_tabs.index + 1} / ${_sourceHubSections.length}',
                    style: text.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  for (final (index, (label, icon))
                      in _sourceHubSections.indexed)
                    ListTile(
                      leading: Icon(
                        icon,
                        color: index == _tabs.index
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      title: Text(
                        label,
                        style: TextStyle(
                          fontWeight: index == _tabs.index
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      trailing: index == _tabs.index
                          ? Icon(Icons.check_rounded, color: colors.primary)
                          : null,
                      selected: index == _tabs.index,
                      selectedTileColor: colors.secondaryContainer.withValues(
                        alpha: 0.5,
                      ),
                      onTap: () => Navigator.pop(sheet, index),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (picked == null || !mounted) return;
    _tabs.animateTo(picked);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('源管理'),
      actions: [
        BarButton(
          icon: Icons.list_rounded,
          tooltip: '全部页签',
          onPressed: _pickSection,
        ),
        const SizedBox(width: 4),
      ],
      bottom: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        tabs: [
          for (final (label, _) in _sourceHubSections) Tab(text: label),
        ],
      ),
    ),
    body: TabBarView(
      controller: _tabs,
      children: [
        OnlineHubTab(store: widget.store),
        InstalledHubTab(
          store: widget.store,
          onOpenGroupManager: () => setState(() => _tabs.index = 4),
        ),
        LocalHubTab(store: widget.store),
        BackupHubTab(store: widget.store),
        SourceManagerPage(store: widget.store, embedded: true),
      ],
    ),
  );
}
