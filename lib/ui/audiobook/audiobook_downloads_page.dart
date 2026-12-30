import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'audiobook_fanqie.dart';
import 'audiobook_screen.dart' show AudiobookCatalogScreen;
import 'audiobook_store.dart';
import '../../core_bridge.dart';
import '../widgets/status_view.dart';

String audiobookSizeText(int bytes) {
  if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
}

class AudiobookDownloadsView extends StatefulWidget {
  const AudiobookDownloadsView({
    super.key,
    required this.store,
    required this.repository,
  });

  final AudiobookStore store;
  final AppRepository repository;

  @override
  State<AudiobookDownloadsView> createState() => _AudiobookDownloadsViewState();
}

class AudiobookDownloadsPage extends StatelessWidget {
  const AudiobookDownloadsPage({
    super.key,
    required this.store,
    required this.repository,
  });

  final AudiobookStore store;
  final AppRepository repository;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('听书下载管理')),
    body: AudiobookDownloadsView(store: store, repository: repository),
  );
}

class _AudiobookDownloadsViewState extends State<AudiobookDownloadsView> {
  late final _api = FanqieAudiobookApi(repository: widget.repository);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_changed);
  }

  @override
  void dispose() {
    widget.store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _pickDirectory() async {
    final path = await FilePicker.getDirectoryPath(dialogTitle: '选择听书下载目录');
    if (path == null || path.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.store.setDownloadDirectory(Directory(path));
      if (mounted) _toast('听书下载目录已更新');
    } catch (error) {
      if (mounted) _toast('目录切换失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetDirectory() async {
    setState(() => _busy = true);
    try {
      await widget.store.resetDownloadDirectory();
      if (mounted) _toast('已恢复默认下载目录');
    } catch (error) {
      if (mounted) _toast('目录切换失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _deleteChapter(AudiobookDownloadFile file) async {
    if (!await _confirm(
      '删除已下载章节？',
      '${file.title}（${audiobookSizeText(file.bytes)}）将从本地移除。',
    )) {
      return;
    }
    await widget.store.deleteDownload(file.bookId, file.chapterId);
  }

  Future<void> _deleteBook(String bookId, String title, int count) async {
    if (!await _confirm('删除整本下载？', '《$title》的 $count 个音频文件将从本地移除。')) {
      return;
    }
    await widget.store.deleteBookDownloads(bookId);
  }

  Future<void> _openBook(String bookId, String title) async {
    FanqieBook? book;
    for (final item in widget.store.shelf) {
      if (item.id == bookId) {
        book = item;
        break;
      }
    }
    for (final entry in widget.store.history) {
      if (entry.book.id == bookId) {
        book = entry.book;
        break;
      }
    }
    book ??= FanqieBook(
      id: bookId,
      title: title,
      author: '',
      category: '',
      cover: '',
      intro: '',
    );
    try {
      await _api.allChapters(bookId);
    } catch (_) {}
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AudiobookCatalogScreen(
          api: _api,
          repository: widget.repository,
          store: widget.store,
          book: book!,
        ),
      ),
    );
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final files = widget.store.downloadedFiles();
    final totalBytes = files.fold<int>(0, (sum, item) => sum + item.bytes);
    final byBook = <String, List<AudiobookDownloadFile>>{};
    for (final file in files) {
      byBook.putIfAbsent(file.bookId, () => []).add(file);
    }
    final directory = widget.store.directory.path;
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        Card(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.folder_open_rounded,
                      size: 20,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '共 ${files.length} 章 · ${audiobookSizeText(totalBytes)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _pickDirectory,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      child: const Text('指定目录'),
                    ),
                    if (widget.store.usingCustomDirectory)
                      TextButton(
                        onPressed: _busy ? null : _resetDirectory,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        child: const Text('默认目录'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  directory,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: byBook.isEmpty
              ? const StatusView(
                  title: '还没有下载听书',
                  message: '在书籍目录里选择章节下载后可在这里管理，也能指定保存目录。',
                  icon: Icons.download_for_offline_outlined,
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                  children: [
                    for (final entry in byBook.entries)
                      _bookGroup(entry.key, entry.value),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _bookGroup(String bookId, List<AudiobookDownloadFile> chapters) {
    final shelfBook = widget.store.shelf.cast<FanqieBook?>().firstWhere(
      (item) => item?.id == bookId,
      orElse: () => null,
    );
    final bookTitle = shelfBook?.title ?? _bookLabel(bookId);
    final bytes = chapters.fold<int>(0, (sum, item) => sum + item.bytes);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ExpansionTile(
        key: ValueKey('audiobook-downloads-$bookId'),
        title: Text(bookTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text('${chapters.length} 章 · ${audiobookSizeText(bytes)}'),
        trailing: IconButton(
          tooltip: '删除整本下载',
          onPressed: () => _deleteBook(bookId, bookTitle, chapters.length),
          icon: const Icon(Icons.delete_outline_rounded),
        ),
        children: [
          ListTile(
            dense: true,
            leading: const Icon(Icons.subdirectory_arrow_right_rounded),
            title: Text('打开《$bookTitle》目录', maxLines: 1),
            onTap: () => _openBook(bookId, bookTitle),
          ),
          for (final file in chapters)
            ListTile(
              key: ValueKey(
                'audiobook-download-${file.bookId}-${file.chapterId}',
              ),
              title: Text(
                file.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(audiobookSizeText(file.bytes)),
              trailing: IconButton(
                tooltip: '删除这一章',
                onPressed: () => _deleteChapter(file),
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
              ),
            ),
        ],
      ),
    );
  }

  String _bookLabel(String bookId) {
    for (final entry in widget.store.history) {
      if (entry.book.id == bookId) return entry.book.title;
    }
    return '书籍 $bookId';
  }
}
