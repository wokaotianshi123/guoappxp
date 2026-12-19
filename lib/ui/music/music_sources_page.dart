import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../music/lx_music.dart';
import '../../music/music_models.dart';
import '../../music/music_store.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/lan_text_input.dart';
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
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setSwitchMode(MusicSourceSwitchMode mode) async {
    if (!_admin) {
      _toast('仅管理员可修改音源切换设置');
      return;
    }
    await _music.setSourceSwitchMode(mode);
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
        fallbackName: fileName?.replaceFirst(
          RegExp(r'\.js$', caseSensitive: false),
          '',
        ),
        importedAt: DateTime.now().millisecondsSinceEpoch,
      );
      final service = LxMusicService(_repository);
      final Map<String, dynamic> initialized;
      try {
        initialized = await service.init(parsed);
      } finally {
        service.dispose();
      }
      final supported = LxMusicService.supportedFromInit(initialized);
      final qualities = LxMusicService.qualitiesFromInit(initialized);
      await _music.saveLxSource(
        parsed.withSupported(supported, qualities: qualities),
      );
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

  Future<void> _link() async {
    if (_busy) return;
    final url = await showDialog<String>(
      context: context,
      builder: (_) => const _LinkMusicScriptDialog(),
    );
    if (!mounted || url == null) return;
    final text = url.trim();
    final uri = Uri.tryParse(text);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      _toast('请输入有效的 http(s) 链接');
      return;
    }
    setState(() => _busy = true);
    try {
      final response = await http
          .get(
            uri,
            headers: const {
              'Accept': 'application/javascript,text/javascript,*/*',
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError('链接返回 HTTP ${response.statusCode}');
      }
      if (response.bodyBytes.length > 4 * 1024 * 1024) {
        throw StateError('链接返回的内容超过 4MB');
      }
      final script = utf8.decode(response.bodyBytes, allowMalformed: true);
      final name = uri.pathSegments.isEmpty ? null : uri.pathSegments.last;
      await _importScript(script, fileName: name);
    } catch (error) {
      _toast('链接导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
                        '兼容落雪音乐（LX Music）2.x 自定义音源脚本。脚本可访问任意公网网站，请只导入你信任的来源。',
                        style: TextStyle(fontSize: 13, height: 1.4),
                      ),
                      Text(
                        _admin
                            ? '搜索歌曲、歌手、歌词由内置平台接口完成；播放地址和补充封面由这里导入的音源脚本解析。'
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
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      const Text(
                        '音频源切换',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          ChoiceChip(
                            label: const Text('轮动切源'),
                            selected:
                                _music.sourceSwitchMode ==
                                MusicSourceSwitchMode.rotate,
                            onSelected: _admin
                                ? (_) => _setSwitchMode(
                                    MusicSourceSwitchMode.rotate,
                                  )
                                : null,
                          ),
                          ChoiceChip(
                            label: const Text('手动切源'),
                            selected:
                                _music.sourceSwitchMode ==
                                MusicSourceSwitchMode.manual,
                            onSelected: _admin
                                ? (_) => _setSwitchMode(
                                    MusicSourceSwitchMode.manual,
                                  )
                                : null,
                          ),
                        ],
                      ),
                      Text(
                        _music.sourceSwitchMode == MusicSourceSwitchMode.rotate
                            ? '当前源加载失败会先重试一次，仍失败则依次切换其它音源；优先尝试曾经成功加载过的源。'
                            : '只使用选中的音源，不自动切换；即使源失效也会保持这个选择。',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (_music.sourceSwitchMode ==
                              MusicSourceSwitchMode.manual &&
                          sources.isNotEmpty)
                        DropdownButtonFormField<String>(
                          key: ValueKey(
                            sources.any(
                                  (source) =>
                                      source.id == _music.manualSourceId,
                                )
                                ? _music.manualSourceId
                                : sources.first.id,
                          ),
                          initialValue:
                              sources.any(
                                (source) => source.id == _music.manualSourceId,
                              )
                              ? _music.manualSourceId
                              : sources.first.id,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: '手动音源',
                            isDense: true,
                          ),
                          items: [
                            for (final source in sources)
                              DropdownMenuItem(
                                value: source.id,
                                child: Text(
                                  source.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _admin
                              ? (value) async {
                                  if (value == null || value.isEmpty) return;
                                  await _music.setManualSourceId(value);
                                }
                              : null,
                        ),
                      if (!_admin)
                        Text(
                          '仅管理员可修改音源切换设置',
                          style: TextStyle(
                            fontSize: 11,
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
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _link,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('从链接导入'),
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
                const Text('仅管理员可导入音源', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 12),
              if (sources.isEmpty)
                const SizedBox(
                  height: 260,
                  child: StatusView(
                    title: '还没有音源脚本',
                    message: '导入落雪音源脚本（.js 文件、粘贴或链接）后即可解析播放地址。',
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
                          if (source.version.isNotEmpty ||
                              source.author.isNotEmpty)
                            [
                              if (source.version.isNotEmpty)
                                'v${source.version}',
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
  State<_PasteMusicScriptDialog> createState() =>
      _PasteMusicScriptDialogState();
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
          const Text('把落雪音源脚本全文粘贴到这里', style: TextStyle(fontSize: 12)),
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

class _LinkMusicScriptDialog extends StatefulWidget {
  const _LinkMusicScriptDialog();

  @override
  State<_LinkMusicScriptDialog> createState() => _LinkMusicScriptDialogState();
}

class _LinkMusicScriptDialogState extends State<_LinkMusicScriptDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (value.isEmpty) return;
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    return AlertDialog(
      title: const Text('链接导入音源'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '填写直接返回落雪音源脚本全文（.js）的链接，例如 GitHub raw 或自建文件地址。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _controller,
              autofocus: !television,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'https://example.com/music-source.js',
              ),
            ),
            if (television) ...[
              const SizedBox(height: 8),
              LanTextScanButton(
                controller: _controller,
                title: '输入音源脚本链接',
                prompt: '在手机上填写落雪音源脚本链接，发送后回填到电视',
              ),
            ],
            const SizedBox(height: 8),
            const Text(
              '下载后会先校验脚本能否初始化，失败不会保存。',
              style: TextStyle(fontSize: 11),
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
          child: FilledButton(onPressed: _submit, child: const Text('导入')),
        ),
      ],
    );
  }
}
