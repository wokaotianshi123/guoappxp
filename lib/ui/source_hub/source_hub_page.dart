import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../settings/source_manager_page.dart';
import '../shell/app_shell.dart';
import '../widgets/focus_ring.dart';
import 'backup_tab.dart';
import 'installed_tab.dart';
import 'local_tab.dart';
import 'online_tab.dart';

enum SourceHubSection {
  online('在线仓库和订阅', Icons.cloud_download_outlined),
  installed('已安装', Icons.inventory_2_outlined),
  local('本地加载', Icons.folder_open_rounded),
  backup('备份与恢复', Icons.archive_outlined),
  groups('分组优化', Icons.account_tree_outlined);

  const SourceHubSection(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// 「我的 › 源管理」：把 XBPQ、小果模块、JS / PY 沙箱源与订阅统一到一处，
/// 按竖式目录逐项进入在线仓库和订阅、已安装、本地加载、备份与恢复与分组优化。
class SourceHubPage extends StatelessWidget {
  const SourceHubPage({super.key, required this.store, this.initialTab = 0});
  final LocalStore store;
  final int initialTab;

  @override
  Widget build(BuildContext context) {
    final sections = SourceHubSection.values;
    if (initialTab > 0 && initialTab < sections.length) {
      return SourceHubSectionPage(store: store, section: sections[initialTab]);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('源管理')),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            for (final section in sections) ...[
              _HubEntry(
                title: section.label,
                icon: section.icon,
                onTap: () => openSourceHubSection(context, store, section),
              ),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }
}

void openSourceHubSection(
  BuildContext context,
  LocalStore store,
  SourceHubSection section,
) => openPage<void>(
  context,
  (_) => SourceHubSectionPage(store: store, section: section),
);

class SourceHubSectionPage extends StatelessWidget {
  const SourceHubSectionPage({
    super.key,
    required this.store,
    required this.section,
  });
  final LocalStore store;
  final SourceHubSection section;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(section.label)),
    body: switch (section) {
      SourceHubSection.online => OnlineHubTab(store: store),
      SourceHubSection.installed => InstalledHubTab(
        store: store,
        onOpenGroupManager: () =>
            openSourceHubSection(context, store, SourceHubSection.groups),
      ),
      SourceHubSection.local => LocalHubTab(store: store),
      SourceHubSection.backup => BackupHubTab(store: store),
      SourceHubSection.groups => SourceManagerPage(
        store: store,
        embedded: true,
      ),
    },
  );
}

class _HubEntry extends StatelessWidget {
  const _HubEntry({
    required this.icon,
    required this.title,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 20,
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 14,
                children: [
                  Icon(icon, size: 22, color: colors.onSurfaceVariant),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
