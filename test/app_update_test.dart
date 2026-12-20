import 'dart:convert';

import 'package:duanju_app/app_update.dart';
import 'package:duanju_app/github_accel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _releaseJson({
  required String tag,
  required List<({String name, int size, String digest})> assets,
}) => jsonEncode({
  'tag_name': tag,
  'name': '小果影视 $tag',
  'body': '更新内容',
  'assets': [
    for (final asset in assets)
      {
        'name': asset.name,
        'size': asset.size,
        'digest': asset.digest,
        'browser_download_url':
            'https://github.com/$updateRepository/releases/download/'
            '$tag/${asset.name}',
      },
  ],
});

/// 只回 API 与发布页两种地址，其余请求一律失败，用来验证回退顺序。
UpdateTextFetch _fetchFor({
  String? api,
  String? page,
  String? assetsFragment,
  List<Uri>? seen,
}) => (uri) async {
  seen?.add(uri);
  final url = '$uri';
  if (url.contains('api.github.com')) {
    if (api == null) throw UpdateFailure('HTTP 403');
    return api;
  }
  if (url.contains('expanded_assets')) {
    if (assetsFragment == null) throw UpdateFailure('HTTP 404');
    return assetsFragment;
  }
  if (url.contains('/releases/latest')) {
    if (page == null) throw UpdateFailure('HTTP 404');
    return page;
  }
  throw UpdateFailure('HTTP 404');
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('版本号', () {
    test('解析三种写法', () {
      expect(AppVersion.parse('2.1.43'), const AppVersion(2, 1, 43));
      expect(
        AppVersion.parse('2.1.43+171'),
        const AppVersion(2, 1, 43, build: 171),
      );
      expect(
        AppVersion.parse('app-v2.1.43-171'),
        const AppVersion(2, 1, 43, build: 171),
      );
      expect(AppVersion.parse('不知道'), isNull);
    });

    test('端上没有构建号时只比主版本号', () {
      final installed = AppVersion.parse('2.1.43')!;
      final release = AppVersion.parse('app-v2.1.43-171')!;
      expect(release > installed, isFalse);
      expect(release == installed, isTrue);
      expect(AppVersion.parse('2.1.44')! > installed, isTrue);
    });

    test('两边都有构建号时才比构建号', () {
      final older = AppVersion.parse('2.1.43+170')!;
      final newer = AppVersion.parse('2.1.43+171')!;
      expect(newer > older, isTrue);
    });
  });

  group('按平台挑安装包', () {
    final assets = [
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-arm64-v8a.apk',
        url: 'https://github.com/a/arm64.apk',
      ),
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-armeabi-v7a.apk',
        url: 'https://github.com/a/v7a.apk',
      ),
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-x86_64.apk',
        url: 'https://github.com/a/x64.apk',
      ),
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-windows-x64.zip',
        url: 'https://github.com/a/portable.zip',
      ),
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-windows-x64-setup.exe',
        url: 'https://github.com/a/setup.exe',
      ),
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-macos-universal.dmg',
        url: 'https://github.com/a/mac.dmg',
      ),
      const UpdateAsset(
        name: 'guoapp-2.1.44+172-ios-unsigned.ipa',
        url: 'https://github.com/a/ios.ipa',
      ),
    ];

    test('安卓按 ABI 精确匹配', () {
      String name(String abi) => pickUpdateAsset(
        assets,
        platform: TargetPlatform.android,
        abi: abi,
      )!.name;
      expect(name('armeabi-v7a'), contains('armeabi-v7a.apk'));
      expect(name('arm64-v8a'), contains('arm64-v8a.apk'));
      expect(name('x86_64'), contains('x86_64.apk'));
      // 拿不到 ABI 时按新版设备常用的 arm64 兜底。
      expect(name(''), contains('arm64-v8a.apk'));
    });

    test('桌面端优先安装包与通用 dmg', () {
      expect(
        pickUpdateAsset(assets, platform: TargetPlatform.windows)!.name,
        endsWith('-windows-x64-setup.exe'),
      );
      expect(
        pickUpdateAsset(assets, platform: TargetPlatform.macOS)!.name,
        endsWith('-macos-universal.dmg'),
      );
      expect(
        pickUpdateAsset(assets, platform: TargetPlatform.iOS)!.name,
        endsWith('-ios-unsigned.ipa'),
      );
    });

    test('Windows 便携版只下便携版 zip', () {
      // exe 旁有 userdata 目录的便携版不能跑安装包：会另装一份到 Program Files，
      // 旧目录和里面的数据都没人管。
      expect(
        pickUpdateAsset(
          assets,
          platform: TargetPlatform.windows,
          portable: true,
        )!.name,
        endsWith('-windows-x64.zip'),
      );
    });

    test('没有对应安装包时返回 null', () {
      expect(
        pickUpdateAsset(const [
          UpdateAsset(name: 'guoapp-2.1.44+172-macos-universal.dmg', url: ''),
        ], platform: TargetPlatform.android),
        isNull,
      );
    });
  });

  group('发布解析', () {
    test('读出 digest 与下载地址', () {
      final release = UpdateRelease.fromJson(
        jsonDecode(
          _releaseJson(
            tag: 'app-v2.1.44-172',
            assets: [
              (
                name: 'guoapp-2.1.44+172-arm64-v8a.apk',
                size: 1024,
                digest: 'sha256:ABCDEF',
              ),
            ],
          ),
        ),
      );
      expect(release?.version, const AppVersion(2, 1, 44));
      expect(release?.assets.single.size, 1024);
      expect(release?.assets.single.sha256, 'abcdef');
      expect(release?.assets.single.url, contains('/releases/download/'));
    });
  });

  group('检查更新', () {
    const current = '2.1.43';

    test('有新版本时给出对应 ABI 的安装包', () async {
      final service = UpdateService(
        fetch: _fetchFor(
          api: _releaseJson(
            tag: 'app-v2.1.44-172',
            assets: [
              (
                name: 'guoapp-2.1.44+172-armeabi-v7a.apk',
                size: 5 * 1024 * 1024,
                digest: 'sha256:new',
              ),
            ],
          ),
        ),
      );
      final check = await service.check(
        currentVersion: current,
        platform: TargetPlatform.android,
        abi: 'armeabi-v7a',
      );
      expect(check.status, UpdateStatus.available);
      expect(check.hasUpdate, isTrue);
      expect(check.asset?.name, endsWith('armeabi-v7a.apk'));
      expect(check.message, contains('2.1.44'));
      // 本机还没记录过 sha256，不算「换了包」。
      expect(check.digestChanged, isNull);
    });

    test('Windows 便携版检查时选便携版 zip', () async {
      final service = UpdateService(
        fetch: _fetchFor(
          api: _releaseJson(
            tag: 'app-v2.1.44-172',
            assets: [
              (
                name: 'guoapp-2.1.44+172-windows-x64-setup.exe',
                size: 1,
                digest: '',
              ),
              (name: 'guoapp-2.1.44+172-windows-x64.zip', size: 1, digest: ''),
            ],
          ),
        ),
      );
      final check = await service.check(
        currentVersion: current,
        platform: TargetPlatform.windows,
        portable: true,
      );
      expect(check.status, UpdateStatus.available);
      expect(check.asset?.name, endsWith('-windows-x64.zip'));
    });

    test('同版本同 sha256 视为已是最新', () async {
      SharedPreferences.setMockInitialValues({
        'appUpdate.digest.guoapp-2.1.43+171-armeabi-v7a.apk': 'same',
      });
      final service = UpdateService(
        fetch: _fetchFor(
          api: _releaseJson(
            tag: 'app-v2.1.43-171',
            assets: [
              (
                name: 'guoapp-2.1.43+171-armeabi-v7a.apk',
                size: 1,
                digest: 'sha256:same',
              ),
            ],
          ),
        ),
      );
      final check = await service.check(
        currentVersion: current,
        platform: TargetPlatform.android,
        abi: 'armeabi-v7a',
      );
      expect(check.status, UpdateStatus.upToDate);
      expect(check.digestChanged, isFalse);
    });

    test('同版本换了 sha256 也算有新包', () async {
      SharedPreferences.setMockInitialValues({
        'appUpdate.digest.guoapp-2.1.43+171-armeabi-v7a.apk': 'old',
      });
      final service = UpdateService(
        fetch: _fetchFor(
          api: _releaseJson(
            tag: 'app-v2.1.43-171',
            assets: [
              (
                name: 'guoapp-2.1.43+171-armeabi-v7a.apk',
                size: 1,
                digest: 'sha256:new',
              ),
            ],
          ),
        ),
      );
      final check = await service.check(
        currentVersion: current,
        platform: TargetPlatform.android,
        abi: 'armeabi-v7a',
      );
      expect(check.status, UpdateStatus.available);
      expect(check.digestChanged, isTrue);
    });

    test('本机版本比发布新时不劝回旧版本', () async {
      SharedPreferences.setMockInitialValues({
        'appUpdate.digest.guoapp-2.1.43+171-armeabi-v7a.apk': 'old',
      });
      final service = UpdateService(
        fetch: _fetchFor(
          api: _releaseJson(
            tag: 'app-v2.1.43-171',
            assets: [
              (
                name: 'guoapp-2.1.43+171-armeabi-v7a.apk',
                size: 1,
                digest: 'sha256:new',
              ),
            ],
          ),
        ),
      );
      final check = await service.check(
        currentVersion: '2.1.44',
        platform: TargetPlatform.android,
        abi: 'armeabi-v7a',
      );
      expect(check.status, UpdateStatus.upToDate);
    });

    test('读不到当前版本时直接失败', () async {
      final service = UpdateService(fetch: _fetchFor(api: '{}'));
      final check = await service.check(
        currentVersion: '',
        platform: TargetPlatform.android,
      );
      expect(check.status, UpdateStatus.failed);
    });

    test('新版本没有本机安装包时给出提示', () async {
      final service = UpdateService(
        fetch: _fetchFor(
          api: _releaseJson(
            tag: 'app-v2.1.44-172',
            assets: [
              (
                name: 'guoapp-2.1.44+172-windows-x64-setup.exe',
                size: 1,
                digest: '',
              ),
            ],
          ),
        ),
      );
      final check = await service.check(
        currentVersion: current,
        platform: TargetPlatform.android,
        abi: 'armeabi-v7a',
      );
      expect(check.status, UpdateStatus.missingAsset);
    });

    test('API 连不上时退回加速前缀的发布页', () async {
      final seen = <Uri>[];
      final service = UpdateService(
        fetch: _fetchFor(
          seen: seen,
          page: '<title>Release app-v2.1.44-172</title>',
          assetsFragment:
              '<a href="/$updateRepository/releases/download/'
              'app-v2.1.44-172/guoapp-2.1.44+172-armeabi-v7a.apk">',
        ),
      );
      final check = await service.check(
        currentVersion: current,
        platform: TargetPlatform.android,
        abi: 'armeabi-v7a',
      );
      expect(check.status, UpdateStatus.available);
      expect(check.asset?.name, 'guoapp-2.1.44+172-armeabi-v7a.apk');
      // 发布页解析出来的下载地址必须带仓库路径，否则加速后会 404。
      expect(
        check.asset?.url,
        'https://github.com/$updateRepository/releases/download/'
        'app-v2.1.44-172/guoapp-2.1.44+172-armeabi-v7a.apk',
      );
      expect(check.asset?.sha256, isEmpty);
      // 先试直连 API，再试加速 API，最后才解析发布页。
      expect('${seen.first}', contains('api.github.com'));
      expect(
        seen.any(
          (uri) =>
              githubAccelPrefixes.any((prefix) => '$uri'.startsWith(prefix)),
        ),
        isTrue,
      );
    });
  });

  test('安装包大小文案', () {
    expect(formatUpdateSize(0), '大小未知');
    expect(formatUpdateSize(512 * 1024), '512 KB');
    expect(formatUpdateSize(3 * 1024 * 1024), '3.0 MB');
    expect(formatUpdateProgress(0, 0), '已下载 0 B');
    expect(
      formatUpdateProgress(1024 * 1024, 4 * 1024 * 1024),
      '1.0 MB / 4.0 MB（25%）',
    );
  });
}
