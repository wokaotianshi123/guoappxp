import 'dart:typed_data';

import 'models.dart' show SourceClass, sourceClassOf;

class SourceModule {
  const SourceModule({
    required this.id,
    required this.name,
    this.version = '',
    this.description = '',
    this.hosts = const [],
    this.capabilities = const [],
    this.adult = false,
    this.category = '',
    this.installed = false,
    this.previous = '',
    this.token = '',
    this.error = '',
    this.idjLogin = false,
    this.idjLoginUrl = '',
    this.idjCapabilities = const [],
  });
  factory SourceModule.fromJson(Map<String, dynamic> json) => SourceModule(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    version: json['version'] as String? ?? '',
    description: json['description'] as String? ?? '',
    hosts: (json['hosts'] as List? ?? const []).whereType<String>().toList(),
    capabilities: (json['capabilities'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    adult: json['adult'] == true,
    category: json['category'] as String? ?? '',
    installed: json['installed'] == true,
    previous: json['previous'] as String? ?? '',
    token: json['token'] as String? ?? '',
    error: json['error'] as String? ?? '',
    idjLogin: json['idjLogin'] == true,
    idjLoginUrl: json['idjLoginUrl'] as String? ?? '',
    idjCapabilities: (json['idjCapabilities'] as List? ?? const [])
        .whereType<String>()
        .toList(),
  );
  final String id;
  final String name;
  final String version;
  final String description;
  final List<String> hosts;
  final List<String> capabilities;
  final bool adult;

  /// 模块作为站源时的类目（shortDrama/video/huangguo/adult），来自清单的
  /// family/category；没写类目的老模块为空。
  final String category;
  final bool installed;
  final String previous;
  final String token;
  final String error;

  /// iDuanJu 插件是否提供账号登录，以及登录页与插件声明的账号能力。
  final bool idjLogin;
  final String idjLoginUrl;
  final List<String> idjCapabilities;

  bool get idjQrLogin =>
      idjCapabilities.contains('authQrStart') &&
      idjCapabilities.contains('authQrPoll');
  bool get idjWebLogin => idjLoginUrl.trim().isNotEmpty;

  /// 类目：清单声明优先，没写的老模块按站源标识兜底——与站源菜单同一份判定
  /// （`sourceClassOf`），内置模块因此也能落进短剧类 / 视频类 / 成人类。
  String get classKey => sourceClassOf(id, category: category);

  /// 类目显示名；认不出（或其他站源）时返回空，界面上归到「未分类」。
  String get classLabel {
    final key = classKey;
    return key == SourceClass.other ? '' : SourceClass.labelOf(key);
  }
}

class ModuleIndexEntry {
  const ModuleIndexEntry({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    this.repo = '',
    this.adult = false,
    this.bundled = false,
  });
  factory ModuleIndexEntry.fromJson(Map<String, dynamic> json) =>
      ModuleIndexEntry(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version'] as String? ?? '',
        description: json['description'] as String? ?? '',
        repo: json['repo'] as String? ?? '',
        adult: json['adult'] == true,
        bundled: json['bundled'] == true,
      );
  final String id;
  final String name;
  final String version;
  final String description;
  final String repo;
  final bool adult;
  final bool bundled;
}

class ModuleStore {
  const ModuleStore(this.entries, {this.warning = ''});
  final List<ModuleIndexEntry> entries;
  final String warning;
}

/// 在线仓库：一个仓库名对应一个 index.json 地址。
class ModuleRepository {
  const ModuleRepository({
    required this.name,
    required this.url,
    this.builtin = false,
  });
  factory ModuleRepository.fromJson(Map<String, dynamic> json) =>
      ModuleRepository(
        name: json['name'] as String? ?? '',
        url: json['url'] as String? ?? '',
        builtin: json['builtin'] == true,
      );
  final String name;
  final String url;

  /// 是否出厂内置仓库。内置仓库在列表里不显示具体地址，但编辑框仍可预填与修改。
  final bool builtin;
  Map<String, dynamic> toJson() => {'name': name, 'url': url};
}

/// 已保存的仓库配置：列表与当前启用的下标。
class ModuleRepositories {
  const ModuleRepositories({
    this.repositories = const [],
    this.active = 0,
    this.warning = '',
  });
  factory ModuleRepositories.fromJson(Map<String, dynamic> json) =>
      ModuleRepositories(
        repositories: [
          for (final row in json['items'] as List? ?? const [])
            ModuleRepository.fromJson(Map<String, dynamic>.from(row as Map)),
        ],
        active: json['active'] as int? ?? 0,
        warning: json['warning'] as String? ?? '',
      );
  final List<ModuleRepository> repositories;
  final int active;
  final String warning;
}

/// 批量准备安装包时单项的结果：成功带 [module]（含 token），失败带 [error]。
class PreparedModule {
  const PreparedModule({this.name = '', this.module, this.error = ''});
  factory PreparedModule.fromJson(Map<String, dynamic> json) => PreparedModule(
    name: json['name'] as String? ?? '',
    module: json['info'] is Map
        ? SourceModule.fromJson(Map<String, dynamic>.from(json['info'] as Map))
        : null,
    error: json['error'] as String? ?? '',
  );
  final String name;
  final SourceModule? module;
  final String error;
  bool get ok => module != null && module!.token.isNotEmpty;
  String get displayName =>
      module?.name.isNotEmpty == true ? module!.name : name;
}

/// 导出的模块包：内容为 zip 字节，另带导出的模块数与标识。
class ModuleExport {
  const ModuleExport({
    required this.bytes,
    this.names = const [],
    this.count = 0,
  });
  final Uint8List bytes;
  final List<String> names;
  final int count;
}

bool isNewerModuleVersion(String latest, String installed) {
  List<int>? parse(String version) {
    final parts = version.split('.').map(int.tryParse).toList();
    return parts.length == 3 && !parts.contains(null)
        ? parts.cast<int>()
        : null;
  }

  final next = parse(latest);
  final current = parse(installed);
  if (next == null) return false;
  if (current == null) return latest != installed;
  for (var index = 0; index < 3; index++) {
    if (next[index] != current[index]) return next[index] > current[index];
  }
  return false;
}

/// 基础三件套的能力名（目录 / 详情 / 播放）。guoappcheng 商店的清单会显式写
/// 这三个，界面统一用「目录、详情和播放」一行表示，不重复列出。
const moduleBaseCapabilityNames = {'catalog', 'detail', 'media'};

/// 商店清单里会写、但本站没有对应实现的能力。列出来只会让人以为装了就有
/// 这些功能，模块详情里一并跳过（装载时按「已声明但不实现」处理）。
const moduleIgnoredCapabilityNames = {
  'routes',
  'homefeed',
  'calendar',
  'skippreset',
};

const moduleCapabilityNames = {
  'search': '搜索',
  'account': '账号登录',
  'suggestions': '搜索联想',
  // guoappcheng 的清单把搜索联想写成 suggest，装载时折成 suggestions。
  'suggest': '搜索联想',
  'recommendations': '推荐',
  'danmaku': '弹幕',
  'devices': '设备注册',
  'rankings': '榜单',
  'seasons': '分季',
  'cover': '封面',
  'metadata': '补充信息',
  'catalogState': '目录状态',
};

String? missingSourceHint(Map<String, int> counts, String unit) {
  final total = counts.values.fold(0, (sum, count) => sum + count);
  return total == 0 ? null : '有 $total $unit来自未安装的站源，在 我的 › 自定义模块 安装后恢复显示';
}
