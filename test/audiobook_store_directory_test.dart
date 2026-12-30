import 'dart:io';

import 'package:duanju_app/ui/audiobook/audiobook_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('听书下载目录可切换、文件可枚举与删除', () async {
    final root = await Directory.systemTemp.createTemp('audiobook-store-');
    addTearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });
    final defaultDir = Directory('${root.path}/default');
    final customDir = Directory('${root.path}/custom');
    final store = await AudiobookStore.openDirectory(
      defaultDir,
      defaultDirectory: defaultDir,
    );
    final audio = store.audioFile('42', '1001');
    await audio.parent.create(recursive: true);
    await audio.writeAsBytes([1, 2, 3, 4]);
    await store.noteChapterTitle('42', '1001', '第一章');

    var files = store.downloadedFiles();
    expect(files, hasLength(1));
    expect(files.single.title, '第一章');
    expect(files.single.bytes, 4);

    await store.setDownloadDirectory(customDir);
    expect(store.directory.path, customDir.path);
    expect(store.usingCustomDirectory, isTrue);
    expect(store.hasLocal('42', '1001'), isTrue);
    files = store.downloadedFiles();
    expect(files, hasLength(1));
    expect(files.single.title, '第一章');

    await store.deleteDownload('42', '1001');
    expect(store.hasLocal('42', '1001'), isFalse);
    expect(store.downloadedFiles(), isEmpty);

    await store.resetDownloadDirectory();
    expect(store.usingCustomDirectory, isFalse);
  });
}
