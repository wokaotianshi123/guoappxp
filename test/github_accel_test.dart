import 'package:duanju_app/github_accel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const raw =
      'https://raw.githubusercontent.com/o/r/main/a.json';
  const release =
      'https://github.com/o/r/releases/download/v1/a.apk';
  const api = 'https://api.github.com/repos/o/r/releases/latest';

  test('GitHub 直链展开 5 个加速前缀加直连', () {
    final urls = githubAccelCandidateUrls(raw);
    expect(urls, hasLength(githubAccelPrefixes.length + 1));
    for (final prefix in githubAccelPrefixes) {
      expect(urls, contains('$prefix$raw'));
    }
    expect(urls.last, raw);
  });

  test('发布页和 API 地址同样展开', () {
    for (final target in [release, api, raw]) {
      final urls = githubAccelCandidateUrls(target);
      expect(urls, hasLength(githubAccelPrefixes.length + 1));
    }
  });

  test('已有加速前缀会归一化，不会重复叠加', () {
    final wrapped = '${githubAccelPrefixes.first}$raw';
    final urls = githubAccelCandidateUrls(wrapped);
    expect(urls, contains(raw));
    expect(
      urls,
      everyElement(isNot(contains('${githubAccelPrefixes.first}${githubAccelPrefixes.first}'))),
    );
  });

  test('非 GitHub 地址保持原样', () {
    const url = 'https://example.com/a.json';
    expect(githubAccelCandidateUrls(url), [url]);
  });

  test('directFirst 把直连放在最前面', () {
    final urls = githubAccelCandidateUrls(raw, directFirst: true);
    expect(urls.first, raw);
    expect(urls, hasLength(githubAccelPrefixes.length + 1));
  });
}
