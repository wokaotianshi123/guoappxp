import 'dart:async';

import 'package:duanju_app/cover_loader.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CountingRepository extends FakeRepository {
  final started = <String>[];
  final pending = <String, Completer<String>>{};
  var cancelled = 0;

  @override
  Future<String> cover(Drama drama, {bool force = false}) {
    started.add(drama.id);
    return (pending[drama.id] = Completer<String>()).future;
  }
}

Drama _drama(String key, {String cover = 'https://img.example/a.jpg'}) =>
    Drama(id: 'hongguo:$key', source: 'hongguo', title: key, cover: cover);

void main() {
  setUp(CoverLoader.reset);
  tearDown(CoverLoader.reset);

  testWidgets('同一张封面并发只请求一次', (tester) async {
    final repository = _CountingRepository();
    final drama = _drama('1');

    final first = CoverLoader.request(repository, drama);
    final second = CoverLoader.request(repository, drama);
    final third = CoverLoader.request(repository, drama);

    expect(identical(first, second), isTrue, reason: '同 key 应共享同一个请求');
    expect(identical(second, third), isTrue);
    expect(CoverLoader.inFlight, 1);

    await tester.pump(const Duration(milliseconds: 200));
    expect(repository.started, ['hongguo:1'], reason: '三个 widget 只应触发一次加载');

    repository.pending['hongguo:1']!.complete('/covers/1.jpg');
    expect(await first.file, '/covers/1.jpg');
    expect(await second.file, '/covers/1.jpg');
    expect(await third.file, '/covers/1.jpg');
    await tester.pump();
    expect(CoverLoader.inFlight, 0);
  });

  testWidgets('不同封面各自请求', (tester) async {
    final repository = _CountingRepository();
    final a = CoverLoader.request(repository, _drama('a'));
    final b = CoverLoader.request(
      repository,
      _drama('b', cover: 'https://img.example/b.jpg'),
    );

    expect(identical(a, b), isFalse);
    expect(CoverLoader.inFlight, 2);
    await tester.pump(const Duration(milliseconds: 200));
    expect(repository.started.toSet(), {'hongguo:a', 'hongguo:b'});
    for (final completer in repository.pending.values) {
      if (!completer.isCompleted) completer.complete('/x.jpg');
    }
    await tester.pump();
  });

  testWidgets('同一部剧换了封面地址算两张', (tester) async {
    final repository = _CountingRepository();
    final one = CoverLoader.request(repository, _drama('1'));
    final two = CoverLoader.request(
      repository,
      _drama('1', cover: 'https://img.example/other.jpg'),
    );
    expect(identical(one, two), isFalse);
    expect(CoverLoader.inFlight, 2);
    one.cancel();
    two.cancel();
    await tester.pump();
  });

  testWidgets('部分使用者放手时请求继续', (tester) async {
    final repository = _CountingRepository();
    final drama = _drama('keep');
    final first = CoverLoader.request(repository, drama);
    final second = CoverLoader.request(repository, drama);

    first.release();
    expect(CoverLoader.inFlight, 1, reason: '还有使用者，请求不该被摘掉');

    await tester.pump(const Duration(milliseconds: 200));
    expect(repository.started, ['hongguo:keep']);
    repository.pending['hongguo:keep']!.complete('/covers/keep.jpg');
    expect(await second.file, '/covers/keep.jpg');
    await tester.pump();
  });

  testWidgets('全部放手时取消，且不算失败', (tester) async {
    final repository = _CountingRepository();
    final drama = _drama('drop');
    final first = CoverLoader.request(repository, drama);
    final second = CoverLoader.request(repository, drama);

    first.release();
    second.release();

    expect(CoverLoader.inFlight, 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(repository.started, isEmpty, reason: '取消的请求不该再发出去');

    // 取消抛的是哨兵错误，调用方按「没拿到」处理。
    await expectLater(first.file, throwsA(isA<CoverCancelled>()));
  });

  testWidgets('取消后重新请求会重新入队', (tester) async {
    final repository = _CountingRepository();
    final drama = _drama('again');
    final first = CoverLoader.request(repository, drama);
    first.cancel();
    expect(CoverLoader.inFlight, 0);

    final second = CoverLoader.request(repository, drama);
    expect(identical(first, second), isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(repository.started, ['hongguo:again']);
    repository.pending['hongguo:again']!.complete('/covers/again.jpg');
    expect(await second.file, '/covers/again.jpg');
    await tester.pump();
  });

  testWidgets('已完成的请求不会被再次取消', (tester) async {
    final repository = _CountingRepository();
    final drama = _drama('done');
    final request = CoverLoader.request(repository, drama);
    await tester.pump(const Duration(milliseconds: 200));
    repository.pending['hongguo:done']!.complete('/covers/done.jpg');
    expect(await request.file, '/covers/done.jpg');

    request.cancel();
    request.release();
    expect(await request.file, '/covers/done.jpg');
    await tester.pump();
  });
}
