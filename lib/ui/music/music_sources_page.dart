import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../music/lx_music.dart';
import '../../music/music_models.dart';
import '../../music/music_store.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

/// 听歌音源：兼容落雪音乐（LX Music）自定义音源脚本，仅管理员可导入。
class MusicSourcesPage extends StatefulWidget {
  const MusicSourcesPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<MusicSourcesPage> createState() => _MusicSourcesPageState();
}

class _MusicSourcesPageState extends State<MusicSourcesPage> {
  late MusicStore _music;
  late AppRepository _repository;
  bool _bound = false;
  bool _busy = false;

  bool get _admin => widget.store.profile.admin;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bound) return;
    _bound = true;
    _repository = AppScope.of(context).repository;
    _music = musicStoreFor(widget.store);
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _importScript(String script, {String? fileName}) async {
    if (!_admin) {
      _toast('仅管理员可导入音源');
      return;
    }
    final text = script.trim();
    if (text.isEmpty) {
      _toast('音源脚本为空');
      return;
    }
    setState(() => _busy = true);
    try {
      final parsed = LxMusicSource.parse(
        text,
        fallbackName: fileName?.replaceFirst(RegExp(r'\.js$', caseSensitive: false), ''),
        importedAt: DateTime.now().millisecondsSinceEpoch,
      );
      final service = LxMusicService(_repository);
      final initialized = await service.init(parsed);
      final supported = LxMusicService.supportedFromInit(initialized);
      await _music.saveLxSource(parsed.withSupported(supported));
      _toast('音源导入成功：${parsed.name}');
    } catch (error) {
      _toast('导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickFile() async {
    if (_busy) return;
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['js'],
      );
      if (file == null) return;
      final size = await file.length();
      if (size == null || size > 4 * 1024 * 1024) {
        _toast('文件过大或无法读取（上限 4MB）');
        return;
      }
      final bytes = await file.readAsBytes();
      await _importScript(
        utf8.decode(bytes, allowMalformed: true),
        fileName: file.name,
      );
    } catch (error) {
      _toast('读取音源文件失败：$error');
    }
  }

  Future<void> _paste() async {
    if (_busy) return;
    final script = await showDialog<String>(
      context: context,
      builder: (_) => const _PasteMusicScriptDialog(),
    );
    if (!mounted || script == null) return;
    await _importScript(script);
  }

  Future<void> _remove(LxMusicSource source) async {
    if (!_admin) {
      _toast('仅管理员可管理音源');
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除音源「${source.name}」？'),
        content: const Text('删除后当前歌曲可能无法继续解析，歌单和最近播放会保留。'),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('删除'),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    await _music.removeLxSource(source.id);
    _toast('已删除音源「${source.name}」');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('音源')),
      body: ListenableBuilder(
        listenable: _music,
        builder: (context, _) {
          final sources = _music.lxSources;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      const Text(
                        '兼容落雪音乐（LX Music）自定义音源脚本。脚本可访问任意公网网站，请只导入你信任的来源。',
                        style: TextStyle(fontSize: 13, height: 1.4),
                      ),
                      Text(
                        _admin
                            ? '搜索歌曲、歌手由内置平台接口完成；播放地址、歌词和封面由这里导入的音源脚本解析。'
                            : '仅管理员可导入音源；普通用户可以使用已导入的音源播放。',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_admin)
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _pickFile,
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('导入音源文件'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _paste,
                      icon: const Icon(Icons.edit_note_rounded),
                      label: const Text('粘贴脚本'),
                    ),
                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                  ],
                )
              else
                const Text(
                  '仅管理员可导入音源',
                  style: TextStyle(fontSize: 12),
                ),
              const SizedBox(height: 12),
              if (sources.isEmpty)
                const SizedBox(
                  height: 260,
                  child: StatusView(
                    title: '还没有音源脚本',
                    message: '点击上方按钮导入落雪音源脚本（.js），再搜索播放。',
                    icon: Icons.library_music_outlined,
                  ),
                )
              else ...[
                Text(
                  '已导入 ${sources.length} 个音源',
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                for (final source in sources)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: const Icon(Icons.library_music_rounded),
                      title: Text(
                        source.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          if (source.description.isNotEmpty) source.description,
                          '平台：${source.platformsLabel}',
                          if (source.version.isNotEmpty || source.author.isNotEmpty)
                            [
                              if (source.version.isNotEmpty) 'v${source.version}',
                              if (source.author.isNotEmpty) source.author,
                            ].join(' · '),
                        ].join('\n'),
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, height: 1.35),
                      ),
                      isThreeLine: source.description.isNotEmpty,
                      trailing: _admin
                          ? IconButton(
                              tooltip: '删除音源',
                              onPressed: () => _remove(source),
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                color: colors.error,
                              ),
                            )
                          : null,
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _PasteMusicScriptDialog extends StatefulWidget {
  const _PasteMusicScriptDialog();

  @override
  State<_PasteMusicScriptDialog> createState() => _PasteMusicScriptDialogState();
}

class _PasteMusicScriptDialogState extends State<_PasteMusicScriptDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('粘贴音源脚本'),
    content: SizedBox(
      width: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '把落雪音源脚本全文粘贴到这里',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _controller,
            autofocus: true,
            minLines: 8,
            maxLines: 14,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: '/**\n * @name ...\n */',
            ),
          ),
        ],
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
          child: const Text('导入'),
        ),
      ),
    ],
  );
}
