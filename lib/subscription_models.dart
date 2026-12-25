/// 订阅导入的共享模型：JS 沙箱与 PY 沙箱共用。
///
/// 导入订阅时先解析出「可勾选条目」，用户在列表里挑完再逐个导入，
/// 导入过程中回调进度（已导入 / 剩余 / 共）。
library;

/// 一条可导入的候选。
class SubscriptionCandidate {
  const SubscriptionCandidate({
    required this.name,
    required this.url,
    this.localPath = '',
    this.detail = '',
    this.version = '',
    this.installedVersion = '',
    this.installed = false,
    this.hasUpdate = false,
    this.installedId = '',
  });

  /// 清单里写的显示名，可能为空（裸地址写法）。
  final String name;

  /// 原始地址：远程是 http(s) 直链，本机订阅里是相对路径（`.\xx.js`）。
  final String url;

  /// 本机订阅 JSON 里的相对地址解析出的绝对路径；远程订阅为空。
  final String localPath;

  /// 列表里显示的第二行，通常是地址或文件名。
  final String detail;

  /// 待导入脚本里解析出的版本号，空串表示脚本未标注版本。
  final String version;

  /// 已安装同源脚本的版本号，未安装时为空串。
  final String installedVersion;

  /// 本机是否已安装同源脚本。
  final bool installed;

  /// 相对已安装版本是否有更新（版本更高，或版本相同但内容不同）。
  final bool hasUpdate;

  /// 探测脚本后确认命中的已安装源标识；没有命中时为空串。
  ///
  /// JS 源用脚本内的 meta.id，PY 源用文件名推导出的 id。更新检查用它把
  /// 订阅条目和实际安装的源精确对应起来。
  final String installedId;

  SubscriptionCandidate copyWith({
    String? version,
    String? installedVersion,
    bool? installed,
    bool? hasUpdate,
    String? installedId,
  }) => SubscriptionCandidate(
    name: name,
    url: url,
    localPath: localPath,
    detail: detail,
    version: version ?? this.version,
    installedVersion: installedVersion ?? this.installedVersion,
    installed: installed ?? this.installed,
    hasUpdate: hasUpdate ?? this.hasUpdate,
    installedId: installedId ?? this.installedId,
  );

  /// 列表标题：没有名字时退回地址末段。
  String get label {
    if (name.trim().isNotEmpty) return name.trim();
    final segment = url.replaceAll(r'\', '/').split('/').last;
    return segment.isEmpty ? url : segment;
  }

  /// 列表副标题。
  String get subtitle {
    if (detail.trim().isNotEmpty) return detail.trim();
    return localPath.isNotEmpty ? localPath : url;
  }

  String get versionLabel {
    final text = version.trim();
    if (text.isEmpty) return '版本未标注';
    return text.startsWith('v') || text.startsWith('V') ? text : 'v$text';
  }
}

/// 一条源更新信息：由订阅里的候选脚本和本机已安装源比较得出。
///
/// 版本号可能为空：部分 PY 订阅源没有版本标注，此时只能根据内容变化
/// 判断有更新，界面显示「可更新（版本未标注）」。
class SourceSubscriptionUpdate {
  const SourceSubscriptionUpdate({
    required this.sourceId,
    required this.name,
    required this.currentVersion,
    required this.version,
    required this.url,
    required this.subscriptionUrl,
    this.fileName = '',
  });

  /// 已安装源的本地标识（不带 `js:` / `py:` 前缀）。
  final String sourceId;
  final String name;

  /// 已安装版本，可能为空。
  final String currentVersion;

  /// 订阅里的候选版本，可能为空。
  final String version;

  /// 订阅条目的脚本下载地址。
  final String url;

  /// 产生这条更新的订阅地址，便于诊断和后续扩展。
  final String subscriptionUrl;

  /// 候选脚本的文件名。
  final String fileName;

  bool get hasVersion => version.trim().isNotEmpty;

  /// 源管理卡片上的更新提示。
  String get label =>
      hasVersion ? '可更新到 $version' : '可更新（版本未标注）';
}

/// 点击更新后的结果。
class SourceUpdateResult {
  const SourceUpdateResult.ok({required this.name, required this.version})
    : error = '';

  const SourceUpdateResult.failed(this.error) : name = '', version = '';

  final String name;
  final String version;
  final String error;

  bool get success => error.isEmpty;
}

final _versionPattern = RegExp(
  r'^(\d{1,9})\.(\d{1,9})\.(\d{1,9})(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$',
);

bool isNewerVersion(String candidate, String baseline) {
  if (candidate.length > 128 || baseline.length > 128) return false;
  final a = _versionPattern.firstMatch(candidate);
  final b = _versionPattern.firstMatch(baseline);
  if (a == null || b == null) return false;
  for (var index = 1; index <= 3; index++) {
    final order = int.parse(
      a.group(index)!,
    ).compareTo(int.parse(b.group(index)!));
    if (order != 0) return order > 0;
  }
  final ap = a.group(4);
  final bp = b.group(4);
  if (ap == null || bp == null) return ap == null && bp != null;
  final ai = ap.split('.');
  final bi = bp.split('.');
  for (var index = 0; index < ai.length && index < bi.length; index++) {
    final left = ai[index];
    final right = bi[index];
    if (left == right) continue;
    final an = RegExp(r'^\d+$').hasMatch(left);
    final bn = RegExp(r'^\d+$').hasMatch(right);
    if (an != bn) return !an;
    if (an) {
      final digitsA = left.replaceFirst(RegExp(r'^0+'), '');
      final digitsB = right.replaceFirst(RegExp(r'^0+'), '');
      final order = digitsA.length == digitsB.length
          ? digitsA.compareTo(digitsB)
          : digitsA.length.compareTo(digitsB.length);
      if (order != 0) return order > 0;
    } else {
      return left.compareTo(right) > 0;
    }
  }
  return ai.length > bi.length;
}

/// 一次导入进度。
class SubscriptionProgress {
  const SubscriptionProgress({
    required this.done,
    required this.total,
    required this.name,
  });

  /// 已处理条数（含失败）。
  final int done;
  final int total;

  /// 当前正在处理的条目名。
  final String name;

  int get remaining => (total - done) < 0 ? 0 : total - done;
}

/// 导入结果：成功与失败分别列出，界面上给一句汇总。
class SubscriptionImportReport {
  const SubscriptionImportReport({
    this.imported = const [],
    this.failed = const [],
  });

  final List<String> imported;
  final List<String> failed;

  int get total => imported.length + failed.length;
  bool get success => imported.isNotEmpty;
}

/// 订阅解析结果。
///
/// [fromSubscription] 为 false 表示地址本身就是一个脚本直链（不是订阅），
/// 调用方可以跳过选择列表直接导入。
class SubscriptionFetch {
  const SubscriptionFetch({
    this.candidates = const [],
    this.fromSubscription = false,
    this.error = '',
    this.notice = '',
  });

  const SubscriptionFetch.failed(this.error)
    : candidates = const [],
      fromSubscription = false,
      notice = '';

  final List<SubscriptionCandidate> candidates;
  final bool fromSubscription;

  /// 致命错误：整份订阅都不可用（下载失败、JSON 解析失败）。
  final String error;

  /// 非致命提示：部分条目被跳过（地址越界、缺脚本文件）。
  /// 不影响其它条目导入，界面上显示在列表顶部。
  final String notice;

  bool get success => candidates.isNotEmpty && error.isEmpty;
}
