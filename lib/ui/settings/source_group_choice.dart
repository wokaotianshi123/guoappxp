import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../source_management.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import 'settings_rows.dart';

/// 添加 / 导入站源后的可选分组。不选（或取消）保持源类型自动分组。
///
/// 只有管理员能改分组配置；普通用户沿用默认分组，不在这里报权限错误。
Future<void> chooseImportGroup(
  BuildContext context,
  LocalStore store,
  Iterable<String> sourceIds, {
  String title = '设置分组',
}) async {
  final ids = [
    for (final id in sourceIds)
      if (id.trim().isNotEmpty) id,
  ];
  if (ids.isEmpty || store.locked || !store.profile.admin) return;
  if (!context.mounted) return;
  final choice = await showDialog<_GroupPick>(
    context: context,
    builder: (_) => _ImportGroupDialog(
      title: title,
      groups: store.sourceLayout.groups(
        store.permittedSources,
        includeEmpty: true,
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  var layout = store.sourceLayout;
  var key = choice.key;
  if (choice.create) {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _GroupNameDialog(),
    );
    if (!context.mounted || name == null) return;
    final clean = name.trim();
    if (clean.isEmpty) return;
    key = 'group:${DateTime.now().microsecondsSinceEpoch}';
    layout = layout.withName(key, clean);
  }
  if (key == null || key.isEmpty) return;
  for (final id in ids) {
    layout = layout.withAssignment(id, key);
  }
  await saveSetting(context, () => store.saveSourceLayout(layout));
}

class _GroupPick {
  const _GroupPick.existing(this.key) : create = false;
  const _GroupPick.create() : key = null, create = true;
  final String? key;
  final bool create;
}

class _ImportGroupDialog extends StatelessWidget {
  const _ImportGroupDialog({required this.title, required this.groups});

  final String title;
  final List<ManagedSourceGroup> groups;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget tile({
      required Widget leading,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
    }) => TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        leading: leading,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
        onTap: onTap,
      ),
    );
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '不选即按站源类型自动分组，之后也可在「分组优化」里调整。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              tile(
                leading: const Icon(Icons.auto_awesome_rounded),
                title: '按站源类型自动分组（默认）',
                subtitle: '小果模块 / XBPQ / JS 沙箱 / PY 沙箱 / 订阅源',
                onTap: () => Navigator.pop(context),
              ),
              for (final group in groups)
                tile(
                  leading: const Icon(Icons.folder_outlined),
                  title: group.name,
                  subtitle: '${group.sources.length} 个站源',
                  onTap: () =>
                      Navigator.pop(context, _GroupPick.existing(group.key)),
                ),
              tile(
                leading: const Icon(Icons.create_new_folder_outlined),
                title: '新建分组…',
                subtitle: '为本批站源创建一个新分组',
                onTap: () => Navigator.pop(context, const _GroupPick.create()),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
      ],
    );
  }
}

class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog();

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建分组'),
      content: SizedBox(
        width: 420,
        child: FormTextField(
          controller: _controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: '分组名称',
            hintText: '例如：常用短剧、备用源',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => Navigator.pop(context, _controller.text),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, _controller.text),
            child: const Text('保存'),
          ),
        ),
      ],
    );
  }
}
