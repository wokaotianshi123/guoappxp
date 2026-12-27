import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import 'playback_handle.dart';
import 'playback_page.dart';

const _directVideoExtensions = [
  'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'ts', 'm3u8', 'mpd', 'wmv', 'rmvb',
];
const _directAudioExtensions = [
  'mp3', 'm4a', 'flac', 'aac', 'ogg', 'wav', 'opus',
];
const _historyKey = 'directPlay.urls.v1';
const _historyLimit = 8;

/// 本地文件 / 网址播放入口（设置 › 播放）。
/// 直连播放不解析站源、不写观看历史，复用完整播控与手势。
class DirectPlayView extends StatefulWidget {
  const DirectPlayView({super.key, required this.store});

  final LocalStore store;

  @override
  State<DirectPlayView> createState() => _DirectPlayViewState();
}

class _DirectPlayViewState extends State<DirectPlayView> {
  final _url = TextEditingController();
  final _title = TextEditingController();
  List<String> _history = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final rows = preferences.getStringList(_historyKey) ?? const [];
      if (mounted) setState(() => _history = rows);
    } catch (_) {}
  }

  Future<void> _remember(String url) async {
    final next = [
      url,
      for (final entry in _history)
        if (entry != url) entry,
    ].take(_historyLimit).toList();
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setStringList(_historyKey, next);
    } catch (_) {}
    if (mounted) setState(() => _history = next);
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _play(String url, {String? title, bool local = false}) async {
    if (_busy) return;
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      _say('请选择本地文件或输入播放网址');
      return;
    }
    if (!local &&
        !trimmed.startsWith('http://') &&
        !trimmed.startsWith('https://')) {
      _say('网址需要以 http:// 或 https:// 开头');
      return;
    }
    final label = (title ?? _title.text).trim();
    final displayTitle = label.isEmpty
        ? (local
            ? Uri.tryParse(trimmed)?.pathSegments.lastOrNull ?? '本地播放'
            : '网址播放')
        : label;
    final mediaUrl = local && !trimmed.startsWith('file://')
        ? Uri.file(trimmed).toString()
        : trimmed;
    setState(() => _busy = true);
    try {
      AppScope.of(context).backgroundPlayback?.stop();
      final detail = DramaDetail(
        Drama(
          id: 'direct:${local ? 'file' : 'url'}:$mediaUrl',
          source: 'direct',
          title: displayTitle,
        ),
        [Episode({'id': '0', 'title': displayTitle}, 1)],
      );
      final plan = PlaybackPlan(url: mediaUrl, local: local);
      final handle = PlaybackHandle(
        repository: AppScope.of(context).repository,
        store: widget.store,
        detail: detail,
        index: 0,
        preopen: false,
        directPlan: plan,
      );
      handle.session.start(0);
      if (!local) await _remember(trimmed);
      if (!mounted) return;
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaybackPage(store: widget.store, handle: handle),
        ),
      );
    } catch (error) {
      _say('无法播放：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickFiles() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: [..._directVideoExtensions, ..._directAudioExtensions],
      dialogTitle: '选择视频或音频文件',
    );
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    await _play(path, title: _title.text, local: true);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  FormTextField(
                    controller: _url,
                    decoration: const InputDecoration(
                      labelText: '播放网址',
                      hintText: 'https://example.com/video.m3u8 或 .mp4',
                    ),
                    url: true,
                    onSubmitted: _busy ? null : (_) => _play(_url.text),
                  ),
                  FormTextField(
                    controller: _title,
                    decoration: const InputDecoration(
                      labelText: '标题（可选）',
                      hintText: '留空则使用文件名或「网址播放」',
                    ),
                  ),
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: FocusRing(
                          radius: 20,
                          child: FilledButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _play(_url.text),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('播放网址'),
                          ),
                        ),
                      ),
                      FocusRing(
                        radius: 20,
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _pickFiles,
                          icon: const Icon(Icons.folder_open_rounded),
                          label: const Text('本地文件'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Text(
                    '最近播放的网址',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  if (_history.isEmpty)
                    Text(
                      '还没有网址播放记录',
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  else
                    for (final entry in _history)
                      Row(
                        spacing: 8,
                        children: [
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: _busy ? null : () => _play(entry),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: Text(
                                  entry,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '填入输入框',
                            onPressed: () => setState(() => _url.text = entry),
                            icon: const Icon(Icons.edit_outlined, size: 18),
                          ),
                          IconButton(
                            tooltip: '移除',
                            onPressed: () async {
                              final next = [
                                for (final row in _history)
                                  if (row != entry) row,
                              ];
                              try {
                                final preferences =
                                    await SharedPreferences.getInstance();
                                await preferences.setStringList(
                                  _historyKey,
                                  next,
                                );
                              } catch (_) {}
                              if (mounted) {
                                setState(() => _history = next);
                              }
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                        ],
                      ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
