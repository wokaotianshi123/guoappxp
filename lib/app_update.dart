import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_device.dart';
import 'github_accel.dart';

/// 更新仓库与加速前缀。
///
/// 安装包与发布页在 GitHub 上，国内直连常常超时，下载时依次尝试
/// [githubAccelPrefixes] 中的可用加速前缀，全部失败后直连 GitHub。
const updateRepository = 'wokaotianshi123/guoappxp';

/// 发布页：端上装不了包（iOS / Linux）时改为打开这里。
const updateReleasesPage =
    'https://github.com/$updateRepository/releases/latest';

/// 记录「某个平台 + 架构最后一次下载的安装包 sha256」的键前缀。
///
/// 同一版本号允许重复发布（工作流里同名 Release 会删掉重建），此时版本号
/// 不变、安装包内容变了，靠这个键区分「已是最新」和「重新出包了」。
const _digestKeyPrefix = 'appUpdate.digest.';

class UpdateFailure implements Exception {
  UpdateFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class UpdateCancelled implements Exception {
  const UpdateCancelled();
  @override
  String toString() => '已取消更新';
}

/// 在线更新下载的取消令牌：关闭正在进行的 HttpClient 连接，下载循环会
/// 立即退出，不再尝试备用地址。
class UpdateDownloadCancellation {
  bool _cancelled = false;
  final Set<HttpClient> _clients = {};

  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final client in List<HttpClient>.of(_clients)) {
      client.close(force: true);
    }
    _clients.clear();
  }

  void _attach(HttpClient client) {
    if (_cancelled) {
      client.close(force: true);
      return;
    }
    _clients.add(client);
  }

  void _release(HttpClient client) {
    _clients.remove(client);
  }
}

/// 形如 `2.1.43` / `2.1.43+171` / `app-v2.1.43-171` 的版本号。
///
/// 端上拿到的通常是 `2.1.43`（没有构建号），发布 tag 是
/// `app-v2.1.43-171`。比较时只有两边都带构建号才比构建号，否则视为同一版本，
/// 免得「2.1.43」永远小于「2.1.43+171」。
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, {this.build = 0});

  final int major;
  final int minor;
  final int patch;
  final int build;

  static final _pattern = RegExp(r'(\d+)\.(\d+)\.(\d+)(?:[+-](\d+))?');

  static AppVersion? parse(String? text) {
    if (text == null) return null;
    final match = _pattern.firstMatch(text.trim());
    if (match == null) return null;
    return AppVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      build: int.tryParse(match.group(4) ?? '') ?? 0,
    );
  }

  @override
  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (build != 0 && other.build != 0) return build.compareTo(other.build);
    return 0;
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;
  bool operator <(AppVersion other) => compareTo(other) < 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() =>
      build == 0 ? '$major.$minor.$patch' : '$major.$minor.$patch+$build';
}

/// 发布里的一个安装包。
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.url,
    this.size = 0,
    this.digest = '',
  });

  final String name;
  final String url;
  final int size;

  /// GitHub API 的 `digest` 字段，形如 `sha256:abc…`；HTML 兜底解析时为空。
  final String digest;

  /// 去掉 `sha256:` 前缀的小写摘要，空串表示拿不到。
  String get sha256 {
    final value = digest.startsWith('sha256:')
        ? digest.substring('sha256:'.length)
        : digest;
    return value.trim().toLowerCase();
  }
}

/// 一次发布。
class UpdateRelease {
  const UpdateRelease({
    required this.tag,
    required this.version,
    this.notes = '',
    this.assets = const [],
  });

  final String tag;
  final AppVersion? version;
  final String notes;
  final List<UpdateAsset> assets;

  /// 解析 GitHub API 的 release JSON。字段缺失时返回 null。
  static UpdateRelease? fromJson(Object? json) {
    if (json is! Map) return null;
    final tag = '${json['tag_name'] ?? ''}';
    final version =
        AppVersion.parse(tag) ?? AppVersion.parse('${json['name'] ?? ''}');
    if (version == null) return null;
    final assets = <UpdateAsset>[];
    for (final item in (json['assets'] as List?) ?? const []) {
      if (item is! Map) continue;
      final name = '${item['name'] ?? ''}';
      final url = '${item['browser_download_url'] ?? ''}';
      if (name.isEmpty || url.isEmpty) continue;
      assets.add(
        UpdateAsset(
          name: name,
          url: url,
          size: item['size'] is int ? item['size'] as int : 0,
          digest: '${item['digest'] ?? ''}',
        ),
      );
    }
    return UpdateRelease(
      tag: tag,
      version: version,
      notes: '${json['body'] ?? ''}',
      assets: assets,
    );
  }
}

/// 按当前平台和 ABI 选安装包。
///
/// 安卓按 ABI 精确匹配（v7a 机器只下 v7a 包）；找不到同 ABI 的包时退回设备
/// 支持的首个 ABI，避免某些自定义构建没有对应产物。
///
/// Windows 分两种装法：安装版（Program Files）下安装包，解压出来的便携版
/// （exe 旁有 userdata 目录）只下便携版 zip —— 便携版跑安装包会另装一份到
/// Program Files，旧目录和里面的 userdata 反而没人管。
UpdateAsset? pickUpdateAsset(
  List<UpdateAsset> assets, {
  required TargetPlatform platform,
  String abi = '',
  bool portable = false,
}) {
  UpdateAsset? firstEndsWith(List<String> suffixes) {
    for (final suffix in suffixes) {
      for (final asset in assets) {
        if (asset.name.toLowerCase().endsWith(suffix)) return asset;
      }
    }
    return null;
  }

  return switch (platform) {
    TargetPlatform.android => firstEndsWith([_androidSuffix(abi)]),
    TargetPlatform.windows => firstEndsWith(
      portable
          ? ['-windows-x64.zip']
          : ['-windows-x64-setup.exe', '-windows-x64.zip'],
    ),
    TargetPlatform.macOS => firstEndsWith([
      '-macos-universal.dmg',
      '-macos-arm64.dmg',
      '-macos-x64.dmg',
    ]),
    TargetPlatform.iOS => firstEndsWith(['-ios-unsigned.ipa', '-ios.ipa']),
    TargetPlatform.linux => firstEndsWith([
      '-web-linux-amd64.zip',
      '-linux-amd64.zip',
    ]),
    TargetPlatform.fuchsia => null,
  };
}

String _androidSuffix(String abi) => switch (abi) {
  'armeabi-v7a' => '-armeabi-v7a.apk',
  'x86_64' => '-x86_64.apk',
  'x86' => '-x86.apk',
  _ => '-arm64-v8a.apk',
};

enum UpdateStatus {
  /// 已经是最新版本（版本号相同且安装包没换）。
  upToDate,

  /// 有新版本，或同版本重新出包。
  available,

  /// 发布了新版本，但里面没有当前平台 / 架构的安装包。
  missingAsset,

  /// 检查失败（网络、解析、版本号）。
  failed,
}

class UpdateCheck {
  const UpdateCheck({
    required this.status,
    required this.message,
    required this.current,
    this.latest,
    this.asset,
    this.digestChanged,
  });

  final UpdateStatus status;
  final String message;
  final String current;
  final AppVersion? latest;
  final UpdateAsset? asset;

  /// null 表示无法判断（发布里没有 sha256，或本机还没记录过）。
  final bool? digestChanged;

  bool get hasUpdate => status == UpdateStatus.available && asset != null;

  String get digestKey {
    final asset = this.asset;
    return asset == null ? '' : '$_digestKeyPrefix${asset.name}';
  }
}

typedef UpdateTextFetch = Future<String> Function(Uri uri);

/// 查询 GitHub Releases、下载升级包并交给系统安装。
class UpdateService {
  UpdateService({
    UpdateTextFetch? fetch,
    Future<SharedPreferences> Function()? preferences,
  }) : _fetch = fetch ?? _defaultFetch,
       _preferences = preferences ?? SharedPreferences.getInstance;

  final UpdateTextFetch _fetch;
  final Future<SharedPreferences> Function() _preferences;

  Future<String> _fetchFirst(Iterable<String> urls) async {
    Object? lastError;
    for (final url in urls) {
      try {
        return await _fetch(Uri.parse(url));
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? StateError('没有可用的更新地址');
  }

  /// 检查是否有新版。
  ///
  /// 版本号更新即视为可用；版本号相同时再比一次安装包 sha256，覆盖「同一版本
  /// 号重新出包」的情况。
  Future<UpdateCheck> check({
    required String currentVersion,
    required TargetPlatform platform,
    String abi = '',
    bool portable = false,
  }) async {
    final current = AppVersion.parse(currentVersion);
    if (current == null) {
      return UpdateCheck(
        status: UpdateStatus.failed,
        message: '无法读取当前版本号',
        current: currentVersion,
      );
    }
    final UpdateRelease? release;
    try {
      release = await latestRelease();
    } catch (failure) {
      return UpdateCheck(
        status: UpdateStatus.failed,
        message: '检查更新失败：$failure',
        current: '$current',
      );
    }
    if (release == null) {
      return UpdateCheck(
        status: UpdateStatus.failed,
        message: '检查更新失败：没有读到发布信息',
        current: '$current',
      );
    }
    final latest = release.version;
    if (latest == null) {
      return UpdateCheck(
        status: UpdateStatus.failed,
        message: '检查更新失败：发布里没有版本号',
        current: '$current',
      );
    }
    final asset = pickUpdateAsset(
      release.assets,
      platform: platform,
      abi: abi,
      portable: portable,
    );
    if (asset == null) {
      return UpdateCheck(
        status: UpdateStatus.missingAsset,
        message: latest > current ? '新版本 $latest 没有当前设备的安装包' : '已是最新版本',
        current: '$current',
        latest: latest,
      );
    }
    final stored = await _storedDigest(asset.name);
    final digest = asset.sha256;
    final changed = digest.isEmpty || stored.isEmpty ? null : stored != digest;
    if (latest > current) {
      return UpdateCheck(
        status: UpdateStatus.available,
        message: '发现新版本 $latest（当前 $current）',
        current: '$current',
        latest: latest,
        asset: asset,
        digestChanged: changed,
      );
    }
    if (latest == current && changed == true) {
      return UpdateCheck(
        status: UpdateStatus.available,
        message: '版本 $latest 的安装包已更新',
        current: '$current',
        latest: latest,
        asset: asset,
        digestChanged: true,
      );
    }
    // 本机版本比发布更新（开发版）时同样算「不用更新」，不能因为安装包
    // sha256 不同就把用户劝回旧版本。
    return UpdateCheck(
      status: UpdateStatus.upToDate,
      message: '已是最新版本（$current）',
      current: '$current',
      latest: latest,
      asset: asset,
      digestChanged: changed,
    );
  }

  /// 读取最新发布。
  ///
  /// 先问 GitHub API（只有它带 sha256），直连失败后依次尝试加速前缀；
  /// 都失败时退回发布页，至少还能拿到版本号和安装包列表。
  Future<UpdateRelease?> latestRelease() async {
    final apiUrl =
        'https://api.github.com/repos/$updateRepository/releases/latest';
    for (final url in githubAccelCandidateUrls(apiUrl, directFirst: true)) {
      try {
        final text = await _fetch(Uri.parse(url));
        final release = UpdateRelease.fromJson(jsonDecode(text));
        if (release != null) return release;
      } catch (_) {
        // 直连被墙或返回非 JSON：换下一条。
      }
    }
    return _releaseFromPage();
  }

  /// 从发布页解析版本号，再从资产列表片段里取安装包。
  /// 这条路径没有 sha256，只能按版本号判断。
  Future<UpdateRelease?> _releaseFromPage() async {
    for (final pageUrl in githubAccelCandidateUrls(updateReleasesPage)) {
      try {
        final page = await _fetch(Uri.parse(pageUrl));
        final tag = RegExp(
          r'app-v\d+\.\d+\.\d+-\d+',
        ).firstMatch(page)?.group(0);
        if (tag == null) continue;
        final assets = <UpdateAsset>[];
        final seen = <String>{};
        try {
          final assetsUrl =
              'https://github.com/$updateRepository/releases/expanded_assets/$tag';
          final html = await _fetchFirst(
            githubAccelCandidateUrls(
              assetsUrl,
              preferredPrefix: githubAccelPrefixOf(pageUrl),
            ),
          );
          // 资产链接是 `/<owner>/<repo>/releases/download/<tag>/<file>`，
          // 必须连仓库两段一起带走，只取 `/releases/download/...` 会丢掉仓库路径。
          for (final match in RegExp(
            r'href="([^"]*releases/download/[^"]+)"',
          ).allMatches(html)) {
            final href = match.group(1)!.replaceAll('&amp;', '&');
            if (href.isEmpty) continue;
            final url = href.startsWith('http')
                ? href
                : 'https://github.com${href.startsWith('/') ? '' : '/'}$href';
            final name = Uri.parse(url).pathSegments.last;
            if (name.isEmpty || !seen.add(url)) continue;
            assets.add(UpdateAsset(name: name, url: url));
          }
        } catch (_) {
          // 拿不到资产列表时只报版本号，让用户在发布页手动挑包。
        }
        return UpdateRelease(
          tag: tag,
          version: AppVersion.parse(tag),
          assets: assets,
        );
      } catch (_) {
        // 换下一条加速前缀。
      }
    }
    return null;
  }

  /// 下载升级包。先走加速链接，失败再直连；拿到内容后校验 sha256。
  ///
  /// [onProgress] 收到已下载字节数与总字节数（总数为 0 表示服务端没给长度）。
  Future<File> download(
    UpdateAsset asset, {
    void Function(int received, int total)? onProgress,
    UpdateDownloadCancellation? cancel,
  }) async {
    if (cancel?.cancelled ?? false) throw const UpdateCancelled();
    final directory = Directory(
      p.join((await getTemporaryDirectory()).path, 'update'),
    );
    await directory.create(recursive: true);
    final target = File(p.join(directory.path, p.basename(asset.name)));
    // 上次已经下好同一个包（比如先跳去开「安装未知应用」权限又回来）就直接用，
    // 几十 MB 不必重下；对不上 sha256 / 大小才删掉重来。
    if (await target.exists()) {
      final usable = asset.sha256.isNotEmpty
          ? await _sha256Of(target) == asset.sha256
          : asset.size > 0 && await target.length() == asset.size;
      if (usable) {
        if (cancel?.cancelled ?? false) throw const UpdateCancelled();
        onProgress?.call(asset.size, asset.size);
        return target;
      }
      await target.delete();
    }
    final urls = githubAccelCandidateUrls(asset.url);
    Object? failure;
    for (final url in urls) {
      if (cancel?.cancelled ?? false) {
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {}
        throw const UpdateCancelled();
      }
      try {
        await _downloadTo(
          Uri.parse(url),
          target,
          onProgress,
          asset.size,
          cancel,
        );
        final digest = await _sha256Of(target);
        if (asset.sha256.isNotEmpty && digest != asset.sha256) {
          await target.delete();
          throw UpdateFailure('升级包校验失败（sha256 不一致）');
        }
        githubAccelRememberSuccess(url);
        return target;
      } catch (error) {
        if (cancel?.cancelled ?? false) {
          try {
            if (await target.exists()) await target.delete();
          } catch (_) {}
          throw const UpdateCancelled();
        }
        failure = error;
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {}
      }
    }
    if (cancel?.cancelled ?? false) throw const UpdateCancelled();
    throw UpdateFailure('升级包下载失败：${failure ?? '未知错误'}');
  }

  /// 记下这次下载的 sha256，下次同版本号重新出包才算「有新内容」。
  Future<void> rememberDownloaded(UpdateCheck check) async {
    final asset = check.asset;
    if (asset == null || asset.sha256.isEmpty) return;
    final preferences = await _preferences();
    await preferences.setString(check.digestKey, asset.sha256);
  }

  Future<String> _storedDigest(String assetName) async {
    final preferences = await _preferences();
    return preferences.getString('$_digestKeyPrefix$assetName') ?? '';
  }

  Future<void> _downloadTo(
    Uri uri,
    File target,
    void Function(int received, int total)? onProgress,
    int expected,
    UpdateDownloadCancellation? cancel,
  ) async {
    if (cancel?.cancelled ?? false) throw const UpdateCancelled();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    cancel?._attach(client);
    try {
      if (cancel?.cancelled ?? false) throw const UpdateCancelled();
      final request = await client.getUrl(uri);
      request.headers.set('User-Agent', 'Mozilla/5.0 (guoapp updater)');
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw UpdateFailure('HTTP ${response.statusCode}');
      }
      final total = response.contentLength > 0
          ? response.contentLength
          : expected;
      final sink = target.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          if (cancel?.cancelled ?? false) throw const UpdateCancelled();
          received += chunk.length;
          sink.add(chunk);
          onProgress?.call(received, total);
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && received != total) {
        throw UpdateFailure('升级包不完整（$received / $total 字节）');
      }
      if (cancel?.cancelled ?? false) throw const UpdateCancelled();
    } finally {
      cancel?._release(client);
      client.close(force: true);
    }
  }

  static Future<String> _sha256Of(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  static Future<String> _defaultFetch(Uri uri) async {
    // 超时压短一些：直连 GitHub 在国内可能一直挂着，检查更新要尽快换到下一条。
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri);
      request.headers.set('User-Agent', 'Mozilla/5.0 (guoapp updater)');
      request.headers.set('Accept', 'application/vnd.github+json, */*');
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw UpdateFailure('HTTP ${response.statusCode}');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        bytes.add(chunk);
      }
      return utf8.decode(bytes.takeBytes(), allowMalformed: true);
    } finally {
      client.close(force: true);
    }
  }
}

/// 升级包交给系统之后的结果。
enum UpdateInstallOutcome {
  /// 安装器 / 系统安装界面已经打开，用户确认后由系统完成安装。
  installing,

  /// 便携版或装不了的平台：文件已下载并打开所在位置，需要用户手动替换。
  manual,
}

/// 升级包交给系统处理：安卓唤起系统安装器，Windows 安装版启动安装包，
/// 便携版打开所在文件夹让用户解压覆盖，其它平台只打开下载页。
Future<UpdateInstallOutcome> installUpdatePackage(
  File file, {
  bool portable = false,
}) async {
  if (Platform.isAndroid) {
    await AppDevice.installApk(file.path);
    return UpdateInstallOutcome.installing;
  }
  if (Platform.isWindows) {
    if (portable || file.path.toLowerCase().endsWith('.zip')) {
      // 便携版正在运行的就是旧 exe，桌面上没法自我替换，只把 zip 指给用户。
      await Process.start('explorer', ['/select,${file.path}']);
      return UpdateInstallOutcome.manual;
    }
    await Process.start(file.path, const [], mode: ProcessStartMode.detached);
    return UpdateInstallOutcome.installing;
  }
  if (Platform.isMacOS) {
    final result = await Process.run('open', [file.path]);
    if (result.exitCode != 0) {
      throw UpdateFailure('打不开安装包：${result.stderr}');
    }
    return UpdateInstallOutcome.installing;
  }
  await openUpdatePage();
  return UpdateInstallOutcome.manual;
}

Future<void> openUpdatePage() async {
  final uri = Uri.parse(updateReleasesPage);
  if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  throw UpdateFailure('无法打开浏览器，请手动访问 $updateReleasesPage');
}

Future<void> openUpdateAssetInBrowser(UpdateAsset asset) async {
  final uri = Uri.tryParse(asset.url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw UpdateFailure('安装包下载地址无效');
  }
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (opened) return;
  throw UpdateFailure('无法打开浏览器，请手动访问 ${asset.url}');
}

String formatUpdateSize(int bytes) => bytes <= 0 ? '大小未知' : _formatBytes(bytes);

/// 下载进度文案：进度条下面的「已下载 / 总共（百分比）」。
String formatUpdateProgress(int received, int total) {
  if (total <= 0) return '已下载 ${_formatBytes(received)}';
  final percent = (received * 100 / total).clamp(0, 100).toStringAsFixed(0);
  return '${_formatBytes(received)} / ${_formatBytes(total)}（$percent%）';
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}
