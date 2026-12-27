import 'package:flutter/material.dart';

import '../../source_modules.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/scan_input_dialog.dart';

void hubToast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));
}

/// 在线仓库/订阅地址输入栏：支持粘贴、扫码输入与一键导入。
class HubUrlField extends StatelessWidget {
  const HubUrlField({
    super.key,
    required this.controller,
    required this.label,
    required this.hint,
    required this.buttonLabel,
    this.helper,
    this.qrTitle,
    this.qrPrompt,
    this.onSubmit,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String label;
  final String hint;
  final String buttonLabel;
  final String? helper;
  final String? qrTitle;
  final String? qrPrompt;
  final Future<void> Function(String url)? onSubmit;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: FormTextField(
                  controller: controller,
                  decoration: InputDecoration(
                    hintText: hint,
                    helperText: helper,
                    isDense: true,
                  ),
                  url: true,
                  enabled: enabled,
                  onSubmitted: enabled ? (_) => _submit() : null,
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: ScanInputButton(
                  controller: controller,
                  title: qrTitle ?? label,
                  prompt: qrPrompt ?? '粘贴 $label 地址后发送',
                  enabled: enabled,
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FocusRing(
              radius: 20,
              child: FilledButton.icon(
                onPressed: enabled ? _submit : null,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(buttonLabel),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    final text = controller.text.trim();
    if (text.isEmpty || onSubmit == null) return;
    await onSubmit!(text);
  }
}

/// 从在线仓库条目中勾选要导入的模块。
Future<List<ModuleIndexEntry>?> pickHubModules(
  BuildContext context,
  List<ModuleIndexEntry> entries,
) => showDialog<List<ModuleIndexEntry>>(
  context: context,
  builder: (dialogContext) => _ModulePickDialog(entries: entries),
);

class _ModulePickDialog extends StatefulWidget {
  const _ModulePickDialog({required this.entries});
  final List<ModuleIndexEntry> entries;

  @override
  State<_ModulePickDialog> createState() => _ModulePickDialogState();
}

class _ModulePickDialogState extends State<_ModulePickDialog> {
  late final Set<String> _selected = {
    for (final entry in widget.entries) entry.id,
  };

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('导入仓库模块（${widget.entries.length} 个）'),
    content: SizedBox(
      width: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              TextButton(
                onPressed: () => setState(() {
                  _selected.addAll(
                    widget.entries.map((entry) => entry.id),
                  );
                }),
                child: const Text('全选'),
              ),
              TextButton(
                onPressed: () => setState(() => _selected.clear()),
                child: const Text('全不选'),
              ),
            ],
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 380),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final entry in widget.entries)
                    CheckboxListTile(
                      value: _selected.contains(entry.id),
                      title: Text(
                        '${entry.name}${entry.version.isEmpty ? '' : ' · ${entry.version}'}',
                      ),
                      subtitle: entry.description.isEmpty
                          ? null
                          : Text(
                              entry.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onChanged: (value) => setState(() {
                        if (value == true) {
                          _selected.add(entry.id);
                        } else {
                          _selected.remove(entry.id);
                        }
                      }),
                    ),
                ],
              ),
            ),
          ),
        ],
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
      FocusRing(
        radius: 20,
        child: FilledButton(
          onPressed: () => Navigator.pop(
            context,
            [
              for (final entry in widget.entries)
                if (_selected.contains(entry.id)) entry,
            ],
          ),
          child: Text('导入 ${_selected.length} 个'),
        ),
      ),
    ],
  );
}

/// 多选源条目的通用弹层（已安装导出 / 备份导出共用）。
Future<Set<String>?> pickHubSourceIds(
  BuildContext context, {
  required List<({String id, String name, String group})> items,
  required String title,
  Set<String> initial = const {},
}) => showDialog<Set<String>>(
  context: context,
  builder: (dialogContext) => _SourceIdsPickDialog(
    items: items,
    title: title,
    initial: initial,
  ),
);

class _SourceIdsPickDialog extends StatefulWidget {
  const _SourceIdsPickDialog({
    required this.items,
    required this.title,
    required this.initial,
  });

  final List<({String id, String name, String group})> items;
  final String title;
  final Set<String> initial;

  @override
  State<_SourceIdsPickDialog> createState() => _SourceIdsPickDialogState();
}

class _SourceIdsPickDialogState extends State<_SourceIdsPickDialog> {
  late final Set<String> _selected = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                TextButton(
                  onPressed: () => setState(
                    () => _selected.addAll(widget.items.map((item) => item.id)),
                  ),
                  child: const Text('全选'),
                ),
                TextButton(
                  onPressed: () => setState(() => _selected.clear()),
                  child: const Text('全不选'),
                ),
                const Spacer(),
                Text(
                  '已选 ${_selected.length}',
                  style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
                ),
              ],
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 400),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final item in widget.items)
                      CheckboxListTile(
                        dense: true,
                        value: _selected.contains(item.id),
                        title: Text(item.name, maxLines: 1),
                        subtitle: Text(item.group),
                        onChanged: (value) => setState(() {
                          if (value == true) {
                            _selected.add(item.id);
                          } else {
                            _selected.remove(item.id);
                          }
                        }),
                      ),
                  ],
                ),
              ),
            ),
          ],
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
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, _selected),
            child: const Text('确定'),
          ),
        ),
      ],
    );
  }
}
