import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../settings/source_manager_page.dart';
import 'backup_tab.dart';
import 'installed_tab.dart';
import 'local_tab.dart';
import 'online_tab.dart';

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
    length: 5,
    vsync: this,
    initialIndex: widget.initialTab,
  );

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('源管理'),
      bottom: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        tabs: const [
          Tab(text: '在线仓库和订阅'),
          Tab(text: '已安装'),
          Tab(text: '本地加载'),
          Tab(text: '备份与恢复'),
          Tab(text: '分组优化'),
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
