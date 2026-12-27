import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog_sort.dart';
import 'diary_service.dart';
import 'drama_skip_range.dart';
import 'download_preferences.dart';
import 'follow_state.dart';
import 'hongguo_series.dart';
import 'local_files.dart';
import 'local_profiles.dart';
import 'local_snapshot.dart';
import 'models.dart';
import 'music/music_models.dart';
import 'playback_preferences.dart';
import 'source_management.dart';
import 'theme_color.dart';
import 'webdav_sync_data.dart';

const _usersFile = LocalFiles.marker;
const _settingsFile = 'settings.json';
const _displayModes = {'auto', 'television', 'phone', 'pad', 'window'};
const _incognitoModes = {'off', 'adult', 'all'};
const _themeModes = {'light', 'dark', 'system'};
const coverBlurLaunchModes = {'off': '关闭', 'adult': '仅限制级', 'all': '全部'};
const _movedFlags = {
  'followSystemColor': 'followSystemColor',
  'autoExport': 'exportAfterDownload',
  'deleteAfterAutoExport': 'deleteAfterAutoExport',
  'deleteAfterManualExport': 'deleteAfterManualExport',
  'televisionKeyboard': 'televisionKeyboard',
};

/// 本地记录变化对云同步的紧急程度。播放进度用 [progress] 合并到定时同步，
/// 增删追剧 / 搜索这类用户明确动作立即触发同步。
enum SyncChange { deferred, progress, edit }

const _movedTexts = {'themeColor'};

/// 没选过站源时的默认源：JS 沙箱里的官方免费短剧（`js:hongguo`）。
///
/// 安装包不再内置红果模块，但脚本源始终随包提供，站源列表里一定会有它；
/// 这里只用于「还没选过」的默认值，用户明确选过哪个就一直是哪个。
const _preferredSource = 'js:hongguo';

const _backupFlags = {
  'exportAfterDownload',
  'deleteAfterAutoExport',
  'deleteAfterManualExport',
  'televisionKeyboard',
  'televisionRecommend',
  'recommendTab',
  'searchAllSources',
  'historyTab',
  'exploreBanner',
  'pureBlack',
  'blurCoversButton',
  'blurCoversOnLaunch',
  'blurAllCovers',
};

/// 备份文件上限。
///
/// 全量备份里会带模块包与 JS / PY 脚本包（base64 后会膨胀约 1/3），
/// 8 MiB 对装了几个模块的用户已经不够用，留足余量。
const backupSizeLimit = 16 << 20;

/// 跟着备份走的机器级偏好。
///
/// 只收用户手动调过的窗口 / 播放器 / 老板键；插件密钥、更新包 sha256、
/// 一次性提示这些本机专属状态留在本机，换设备不该带过去。
const _backupPreferences = {
  'sideBarExpanded',
  'playerWide',
  'playerVolume',
  'bossKey',
};

const _blocked = '本地用户配置损坏，已锁定访问。原始记录已保留，请重新读取或从备份恢复。';
const _unreadable = '读写本地记录时系统报错，已锁定访问，原有记录已保留。请稍后重新读取；反复出现时请查看日记里的报错内容。';

String _userFile(String id, String name) => 'users/$id/$name.json';

List<Object?> _list(Object? value) => value is List ? value : const [];
Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : {};
Iterable<Map<String, dynamic>> _rows(Object? value) =>
    _list(value).whereType<Map>().map(Map<String, dynamic>.from);

/// 只用于「应用配置变化」的窄通道，避免高频状态回调重建整棵树。
class _AppConfigNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

class LocalStore extends ChangeNotifier {
  LocalStore._(this.preferences, this.files, this._pinHasher);

  static Future<LocalStore> open(
    SharedPreferences preferences,
    LocalFiles files, {
    Future<String> Function(String, String)? pinHasher,
  }) async {
    final store = LocalStore._(preferences, files, pinHasher ?? hashProfilePin);
    await store._initialize();
    // 加载完成后再记基线：否则第一处 _notify() 会因为 key 是 null 而误判
    // 「配置变了」，白重建一次整棵树。
    store._appConfigKey = store._appConfigSignature();
    return store;
  }

  final SharedPreferences preferences;
  final LocalFiles files;
  final Future<String> Function(String pin, String salt) _pinHasher;
  final Map<String, WatchEntry> _history = {};
  final Map<String, Drama> _favorites = {};
  final Map<String, FollowState> _followStates = {};
  Map<String, FollowCheck> _followChecks = {};
  Map<String, Object?> _settings = {};
  Map<String, Object?> _userSettings = {};
  SyncMeta _syncMeta = const SyncMeta();
  final List<void Function(SyncChange change)> _syncListeners = [];
  Future<void> _writes = Future<void>.value();
  List<LocalProfile> _profiles = [];
  String _current = 'default';
  bool? _forceLogin;
  bool _locked = false;
  bool _disposed = false;
  bool _erased = false;
  String? _configurationError;

  /// 只发「应用配置变化」的窄通道。顶层 UI 监听它，避免进度/追剧更新触发全树重建。
  final _appConfig = _AppConfigNotifier();
  Object? _appConfigKey;
  int _epoch = 0;
  int _failures = 0;
  DateTime _retryAfter = DateTime(2000);

  Future<void> _initialize() async {
    try {
      await _load();
    } on FileSystemException catch (error) {
      DiaryService.add('[存储] 读写本地记录失败，原有记录已保留：$error');
      _block(_unreadable);
    }
  }

  Future<void> _load() async {
    try {
      if (!await files.exists()) await _migrate();
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    _settings = await _readMap(_settingsFile);
    SourceSite.arrange(sourceOrder);
    _restoreCustomSources();
    try {
      final users = await files.read(_usersFile);
      if (users is! Map) throw const FormatException('用户配置无效');
      _profiles = _readProfiles(users['profiles']);
      _current = users['active'] is String
          ? users['active'] as String
          : 'default';
      _forceLogin = users['forceLogin'] is bool
          ? users['forceLogin'] as bool
          : null;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    if (!_profiles.any((profile) => profile.id == _current)) {
      _current = _profiles.firstWhere((profile) => profile.admin).id;
    }
    _configurationError = null;
    _locked = forceLogin && profile.protected;
    await _loadUser();
  }

  Future<void> _migrate() async {
    final snapshot = LocalSnapshot(preferences);
    String? text(String key) => snapshot.getString(key);
    T decoded<T>(String? raw, T fallback) {
      try {
        final value = raw == null ? null : jsonDecode(raw);
        return value is T ? value : fallback;
      } catch (_) {
        return fallback;
      }
    }

    String key(String name, String id) =>
        id == 'default' ? name : 'profile.$id.$name';
    final rawProfiles = text('profiles');
    if (rawProfiles == null &&
        (text('activeProfile') != null ||
            snapshot.values.keys.any((key) => key.startsWith('profile.')))) {
      throw const FormatException('已有用户配置缺失');
    }
    final profiles = rawProfiles == null
        ? [const LocalProfile(id: 'default', name: '管理员', admin: true)]
        : _readProfiles(jsonDecode(rawProfiles));
    final contents = <String, Object?>{
      _settingsFile: {
        'displayMode': ?text('displayMode'),
        'themeMode': ?text('themeMode'),
        'sourceSwitches': decoded<Map>(text('sourceSwitches'), {}),
        for (final entry in _movedFlags.entries)
          if (preferences.get(entry.key) case final bool value)
            entry.value: value,
        for (final name in _movedTexts)
          if (preferences.get(name) case final String value) name: value,
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': text('activeProfile') ?? 'default',
        'forceLogin': ?snapshot.getBool('forceLogin'),
      },
    };
    for (final profile in profiles) {
      final id = profile.id;
      final checks = preferences.get('followChecks.$id');
      contents.addAll({
        _userFile(id, 'history'): readJsonList(text(key('history', id))),
        _userFile(id, 'favorites'): readJsonList(text(key('favorites', id))),
        _userFile(id, 'followStates'): decoded<Map>(
          text(key('followStates', id)),
          {},
        ),
        _userFile(id, 'followChecks'): decoded<Map>(
          checks is String ? checks : null,
          {},
        ),
        _userFile(id, 'settings'): {
          'source': ?text(key('source', id)),
          'playback': decoded<Map>(text(key('playback', id)), {}),
          'downloadPreferences': decoded<Map>(
            text(key('downloadPreferences', id)),
            {},
          ),
          'recentSearches': decoded<List>(text(key('recentSearches', id)), []),
        },
      });
    }
    await files.replaceAll(contents);
    await _removeLegacy();
  }

  Future<void> _removeLegacy() async {
    for (final key in preferences.getKeys().toList()) {
      if (LocalSnapshot.legacy(key) ||
          _movedFlags.containsKey(key) ||
          _movedTexts.contains(key)) {
        await preferences.remove(key);
      }
    }
  }

  Future<Object?> _readFile(String name) async {
    try {
      return await files.read(name);
    } on FormatException {
      DiaryService.add('[存储] $name 内容无法解析，已改名保留，按空记录继续');
      await files.quarantine(name).catchError((Object _) {});
      return null;
    }
  }

  Future<Map<String, Object?>> _readMap(String name) async =>
      _map(await _readFile(name));

  Future<void> _loadUser() async {
    _history.clear();
    _favorites.clear();
    _followStates.clear();
    _followChecks = {};
    _syncMeta = const SyncMeta();
    _userSettings = {};
    if (_configurationError != null) return;
    final id = _current;
    _userSettings = await _readMap(_userFile(id, 'settings'));
    for (final row in _rows(await _readFile(_userFile(id, 'history')))) {
      try {
        final entry = WatchEntry.fromJson(row);
        _history[entry.drama.id] = entry;
      } catch (_) {}
    }
    for (final row in _rows(await _readFile(_userFile(id, 'favorites')))) {
      try {
        final drama = Drama.fromJson(row);
        _favorites[drama.id] = drama;
      } catch (_) {}
    }
    final states = _map(await _readFile(_userFile(id, 'followStates')));
    for (final drama in _favorites.values) {
      try {
        _followStates[drama.id] = FollowState.fromJson(
          Map<String, dynamic>.from(states[drama.id] as Map),
        );
      } catch (_) {
        _followStates[drama.id] = FollowState.initial(drama);
      }
    }
    final checks = _map(await _readFile(_userFile(id, 'followChecks')));
    for (final entry in checks.entries) {
      try {
        _followChecks[entry.key] = FollowCheck.fromJson(entry.value);
      } catch (_) {}
    }
    try {
      _syncMeta = SyncMeta.fromJson(await _readFile(_userFile(id, 'syncMeta')));
    } catch (_) {
      _syncMeta = const SyncMeta();
    }
  }

  static List<LocalProfile> _readProfiles(dynamic records) {
    final profiles = (records as List)
        .map(
          (row) => LocalProfile.fromJson(Map<String, dynamic>.from(row as Map)),
        )
        .toList();
    if (profiles.isEmpty ||
        profiles.length > 20 ||
        profiles.map((profile) => profile.id).toSet().length !=
            profiles.length ||
        profiles.where((profile) => profile.admin).length != 1 ||
        (profiles.length > 1 &&
            !profiles.firstWhere((profile) => profile.admin).protected)) {
      throw const FormatException('用户配置无效');
    }
    return profiles;
  }

  void _block(String message) {
    _configurationError = message;
    _locked = true;
    _profiles = [
      const LocalProfile(id: 'default', name: '配置待恢复', download: false),
    ];
    _current = 'default';
    _forceLogin = null;
    _history.clear();
    _favorites.clear();
    _followStates.clear();
    _followChecks = {};
    _userSettings = {};
    _epoch++;
  }

  void _notify() {
    if (_disposed) return;
    // 只有「应用外观 / 身份 / 站源」这类配置变化才唤醒整棵树。
    //
    // 以前任何一次 `_notify()`（保存进度、追剧更新、下载状态……）都会让
    // `app.dart` 顶层的 ListenableBuilder 重建 MaterialApp + AppScope + 外壳，
    // 属于典型的全树重建。现在拆成两条通道：
    // - `appConfig`：配置签名变了才发，顶层只监听这个；
    // - `notifyListeners()`：所有页面照旧监听，行为不变。
    final signature = _appConfigSignature();
    final changed = signature != _appConfigKey;
    _appConfigKey = signature;
    if (changed) _appConfig.emit();
    notifyListeners();
  }

  void addSyncListener(void Function(SyncChange change) listener) {
    _syncListeners.add(listener);
  }

  /// 听歌数据由 [MusicStore] 写在 SharedPreferences 里，不走本类文件；
  /// 这里补上同步通知，让 WebDAV 能感知音源、歌单和最近播放的变化。
  void markMusicChanged(SyncChange change) => _notifySync(change);

  void removeSyncListener(void Function(SyncChange change) listener) {
    _syncListeners.remove(listener);
  }

  void _notifySync([SyncChange change = SyncChange.edit]) {
    if (_disposed) return;
    for (final listener in List.of(_syncListeners)) {
      listener(change);
    }
  }

  /// 只反映「会影响整棵 UI 结构 / 主题」的配置。
  ///
  /// 进度、追剧、下载这些高频变化不进签名——它们由页面各自监听 store 处理。
  ///
  /// 站源用 id 串而不是 `SourceSite.values`：后者是每次 `arrange()` 重建的
  /// 新列表实例，放进签名里会按引用比较、永远判成「变了」，等于没隔离。
  String _appConfigSignature() =>
      '${locked ? 1 : 0}'
      '|$_epoch'
      '|$displayMode'
      '|$themeMode'
      '|${followSystemColor ? 1 : 0}'
      '|${themeColor.name}'
      '|${pureBlack ? 1 : 0}'
      '|${blurCoversButton ? 1 : 0}'
      '|$blurCoversLaunch'
      '|${blurAllCovers ? 1 : 0}'
      '|${glassDock ? 1 : 0}'
      '|$homeLayout'
      '|${historyTab ? 1 : 0}'
      '|${televisionRecommend ? 1 : 0}'
      '|${recommendTab ? 1 : 0}'
      '|${sideBarExpanded ? 1 : 0}'
      '|$source'
      '|${SourceSite.values.map((site) => site.id).join(",")}';

  /// 已登记的本地自定义源（原生核心为准，这里只缓存展示用）。
  List<CustomSourceSite> _customSources = [];
  void _restoreCustomSources() {
    final raw = _settings['customSources'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final rows = jsonDecode(raw);
        if (rows is List) {
          _customSources = [
            for (final row in rows)
              if (row is Map)
                CustomSourceSite.fromJson(Map<String, dynamic>.from(row)),
          ];
        }
      } catch (_) {
        _customSources = [];
      }
    }
    // 自定义源不在核心注册表里，显示名只能靠这张表（详情页 / 播放页 /
    // 搜索副标题都走 SourceSite.byId）。
    SourceSite.installCustom(_customSources.map((site) => site.asSourceSite));
  }

  List<CustomSourceSite> get customSources => List.unmodifiable(_customSources);

  /// 把核心返回的自定义源列表落到内存并持久化。
  /// 写盘失败也要让内存里的列表生效：源栏、搜索都靠它拿到自定义源 id，
  /// 一旦这里中断，新导入的源会彻底看不见；错误仍抛给上层提示用户。
  Future<void> syncCustomSources(List<CustomSourceSite> sources) async {
    final sorted = List<CustomSourceSite>.of(sources)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    Error? failure;
    try {
      await _setting(
        'customSources',
        jsonEncode(sorted.map((site) => site.toJson()).toList()),
      );
    } catch (error) {
      failure = error is Error ? error : StateError('$error');
    }
    _customSources = sorted;
    SourceSite.installCustom(sorted.map((site) => site.asSourceSite));
    _notify();
    if (failure != null) throw failure;
  }

  void sourcesChanged() => _notify();

  ({Map<String, int> follows, Map<String, int> history})
  missingSourceRecords() {
    Map<String, int> count(Iterable<String> sources) {
      final counts = <String, int>{};
      for (final source in sources) {
        if (!SourceSite.isAvailable(source)) {
          counts[source] = (counts[source] ?? 0) + 1;
        }
      }
      return counts;
    }

    if (locked) return (follows: const {}, history: const {});
    return (
      follows: count(_favorites.values.map((drama) => drama.source)),
      history: count(_history.values.map((entry) => entry.drama.source)),
    );
  }

  Future<void> _write(String name, Object? value) async {
    try {
      await files.write(name, value);
    } catch (_) {
      throw StateError('未能保存，原有记录已保留；请检查存储空间和权限后重试');
    }
  }

  String? get configurationError => _configurationError;
  List<LocalProfile> get profiles => List.unmodifiable(_profiles);
  LocalProfile get profile =>
      _profiles.firstWhere((profile) => profile.id == _current);
  bool get locked => _locked || _configurationError != null;
  int get profileEpoch => _epoch;

  /// 窄通道：只在应用配置变化时通知。顶层 UI 监听这个而不是整个 store。
  Listenable get appConfig => _appConfig;

  bool get forceLogin {
    if (_configurationError != null) return true;
    final admin = _profiles.firstWhere((profile) => profile.admin);
    return _forceLogin ?? admin.protected;
  }

  bool get canDownload => !locked && (profile.admin || profile.download);
  bool get adminProtected =>
      _profiles.firstWhere((profile) => profile.admin).protected;

  Future<void> verifyAdmin(String pin) => _queue(
    () => _checkPin(_profiles.firstWhere((profile) => profile.admin), pin),
  );

  Future<List<String>> eraseAll(Future<List<String>> Function() wipe) async {
    var leftover = const <String>[];
    await _queue(() async {
      _requireAdmin();
      leftover = await wipe();
      _erased = true;
      await preferences.clear();
    });
    return leftover;
  }

  /// 自定义源（MacCMS / XBPQ 规则）不在核心的注册源列表里，因此不能拿
  /// [SourceSite.isAvailable] 去卡它们；它和站源模块一样属于「谁用谁配」的
  /// 本机内容——谁加的源谁自己看，装上就属于这台设备——两者都不参与用户级源
  /// 权限判定，只看各自的显示开关。其余源仍按核心列表 + 用户权限判定。
  bool allowsSource(String source, {bool ignoreSwitch = false}) =>
      !locked &&
      (SourceSite.isCustomId(source) ||
          SourceSite.isJsId(source) ||
          SourceSite.isPyId(source) ||
          (SourceSite.isAvailable(source) &&
              (SourceSite.isModule(source) || profile.allows(source)))) &&
      (ignoreSwitch || sourceEnabled(source));
  List<SourceSite> get sources => [
    ...SourceSite.values.where((site) => allowsSource(site.id)),
    for (final site in _customSources)
      if (allowsSource(site.id)) site.asSourceSite,
    for (final site in SourceSite.jsValues)
      if (allowsSource(site.id)) site,
    for (final site in SourceSite.pyValues)
      if (allowsSource(site.id)) site,
  ];
  List<SourceSite> get permittedSources => [
    for (final site in SourceSite.values)
      if (!locked && (site.module || profile.allows(site.id))) site,
    for (final site in _customSources)
      if (!locked) site.asSourceSite,
    for (final site in SourceSite.jsValues)
      if (!locked) site,
    for (final site in SourceSite.pyValues)
      if (!locked) site,
  ];

  /// 站源是否在发现、搜索、追剧等入口显示。
  ///
  /// 用户没有显式开关过的站源按内容分级决定默认值：限制级站源（内置的成人
  /// 模块）默认关闭，其余默认开启。
  /// 用户手动开关一次之后以开关记录为准，升级新增的限制级模块也不会把已开启的
  /// 翻回关闭。
  bool sourceEnabled(String source) => switch (_settings['sourceSwitches']) {
    final Map switches when switches[source] is bool =>
      switches[source] as bool,
    _ => !SourceSite.isAdult(source),
  };

  Future<void> setSourceEnabled(String source, bool enabled) {
    // 自定义源 / JS 沙箱源不在核心注册源列表里，但显示开关要能正常切换。
    if (!SourceSite.isCustomId(source) &&
        !SourceSite.isJsId(source) &&
        !SourceSite.isAvailable(source)) {
      return Future.error(StateError('站源无效'));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final switches = {..._map(_settings['sourceSwitches']), source: enabled};
      await _saveSettings({..._settings, 'sourceSwitches': switches});
    });
  }

  List<String> get sourceOrder =>
      _list(_settings['sourceOrder']).whereType<String>().toList();

  Future<void> setSourceOrder(List<String> order) {
    if (order.any((id) => !validSourceId(id))) {
      return Future.error(StateError('站源无效'));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final merged = {...order, ...sourceOrder}.take(100).toList();
      await _saveSettings({..._settings, 'sourceOrder': merged});
    });
  }

  /// 站源分组配置（改名 / 顺序 / 归属 / 折叠）。和站源开关一样属于本机偏好，
  /// 只有管理员能改；普通用户看到的始终是管理员整理好的分组。
  SourceLayout get sourceLayout =>
      SourceLayout.fromJson(_settings['sourceLayout']);

  Future<void> saveSourceLayout(SourceLayout layout) {
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      await _saveSettings({..._settings, 'sourceLayout': layout.toJson()});
    });
  }

  /// 折叠只是查看方式，不涉及站源开关，普通用户也能改；分组改名 / 归属 / 顺序
  /// 仍走 [saveSourceLayout]，只有管理员能改。
  Future<void> setSourceGroupCollapsed(String group, bool collapsed) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final layout = sourceLayout.withCollapsed(group, collapsed);
      await _saveSettings({..._settings, 'sourceLayout': layout.toJson()});
    });
  }

  /// 一次切换整组站源。整组隐藏就是把这组源逐个关掉，仍然走同一份
  /// `sourceSwitches`，发现、搜索、追剧等处不需要再认一套「整组隐藏」状态。
  Future<void> setSourcesEnabled(Iterable<String> sources, bool enabled) {
    final ids = <String>{};
    for (final source in sources) {
      if (SourceSite.isCustomId(source) ||
          SourceSite.isJsId(source) ||
          SourceSite.isPyId(source) ||
          SourceSite.isAvailable(source)) {
        ids.add(source);
      }
    }
    if (ids.isEmpty) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final switches = {
        ..._map(_settings['sourceSwitches']),
        for (final id in ids) id: enabled,
      };
      await _saveSettings({..._settings, 'sourceSwitches': switches});
    });
  }

  List<String> _restoredModules = const [];

  List<String> takeRestoredModules() {
    final modules = _restoredModules;
    _restoredModules = const [];
    return modules;
  }

  /// 备份已经带回模块包并装好时，清掉「下次启动到仓库补装」的待办，
  /// 免得离线启动还要去拉模块仓库、再报一次取不到索引。
  void clearRestoredModules() => _restoredModules = const [];

  Map<String, FollowCheck> get followChecks => Map.of(_followChecks);

  Future<void> saveFollowChecks(
    Map<String, FollowCheck> checks, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) return;
    final kept = {
      for (final entry in checks.entries)
        if (_favorites.containsKey(entry.key)) entry.key: entry.value,
    };
    await _write(_userFile(_current, 'followChecks'), {
      for (final entry in kept.entries) entry.key: entry.value.toJson(),
    });
    _followChecks = kept;
  });

  List<WatchEntry> get history =>
      _history.values
          .where((entry) => allowsSource(entry.drama.source))
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  List<Drama> get favorites => _favorites.values
      .where((drama) => allowsSource(drama.source))
      .toList()
      .reversed
      .toList();
  WatchEntry? watched(String id) {
    final entry = _history[id];
    return entry != null && allowsSource(entry.drama.source) ? entry : null;
  }

  bool isFavorite(String id) =>
      _favorites[id] != null && allowsSource(_favorites[id]!.source);
  FollowState? following(String id) =>
      isFavorite(id) ? _followStates[id] : null;

  bool _flag(String key, bool fallback) => switch (_settings[key]) {
    final bool value => value,
    _ => fallback,
  };

  String get displayMode {
    final value = _settings['displayMode'];
    return _displayModes.contains(value) ? value as String : 'auto';
  }

  /// 无痕浏览：off / adult / all。命中的站源不落盘（观看记录、搜索记录、
  /// 日记、本地缓存全不写），退出后自动回退到开启前的站源（#311）。
  String get incognitoBrowse {
    final value = _settings['incognitoBrowse'];
    return _incognitoModes.contains(value) ? value as String : 'off';
  }

  String get themeMode {
    final value = _settings['themeMode'];
    return _themeModes.contains(value) ? value as String : 'dark';
  }

  bool get followSystemColor => _flag('followSystemColor', true);

  /// 底部导航是否用玻璃折射底栏。默认开；电视端不适用（见 glassDockSupported），
  /// 低端机或觉得费电的人可以在 设置 › 外观 里关掉，退回普通 Material 底栏
  /// 并同时减弱全局转场 / 动画。
  bool get glassDock => _flag('glassDock', true);

  /// 首页/详情/播放器布局：`xiaoguo` = 小果布局（可选），
  /// `tangguo` = 糖果布局（默认，移植自 tangguoapp 的 V3 首页、详情与按钮式播放器）。
  String get homeLayout =>
      _settings['homeLayout'] == 'xiaoguo' ? 'xiaoguo' : 'tangguo';
  bool get candyLayout => homeLayout == 'tangguo';
  ThemeColor get themeColor =>
      ThemeColor.byName(_settings['themeColor']) ?? ThemeColor.orange;
  bool get sideBarExpanded => preferences.getBool('sideBarExpanded') ?? true;

  /// 「模块已移到 我的 › 自定义模块」这条提示是否已经弹过。只弹一次，之后不再打扰。
  bool get modulesMovedHintShown =>
      preferences.getBool('modulesMovedHintShown') ?? false;
  bool get playerWide => preferences.getBool('playerWide') ?? false;
  double get playerVolume => preferences.getDouble('playerVolume') ?? 100;
  ({double left, double top, double extent})? get miniWindow {
    final values = preferences
        .getString('miniWindow')
        ?.split(',')
        .map(double.tryParse)
        .toList();
    if (values == null || values.length != 3 || values.contains(null)) {
      return null;
    }
    return (left: values[0]!, top: values[1]!, extent: values[2]!);
  }

  bool get televisionKeyboard => _flag('televisionKeyboard', false);

  /// 电视端顶部导航是否显示「推荐」标签。
  ///
  /// 默认关闭：电视上推荐流整屏播放，一进页面就抢解码器与网络，而遥控器
  /// 操作它比手机 / 平板别扭得多（上下换剧只能靠顶部三个按钮）。想要的人
  /// 可以在 设置 › 外观 里打开。非电视模式不受这个开关影响。
  bool get televisionRecommend => _flag('televisionRecommend', false);

  /// 手机 / 平板 / 桌面端导航是否显示「推荐」标签。
  ///
  /// 与电视端的 [televisionRecommend] 一样默认隐藏，避免一进首页就抢解码器
  /// 与网络；需要的人在 设置 › 外观 › 显示推荐页 里打开。
  bool get recommendTab => _flag('recommendTab', false);

  /// 「全部源」搜索偏好：默认关闭，打开后搜索页并发查所有已开启的站源。
  bool get searchAllSources => _flag('searchAllSources', false);
  bool get historyTab => _flag('historyTab', true);

  /// 发现页顶部的横幅卡片（继续观看 / 今日推荐）。关掉后这两张卡片不显示，
  /// 内容直接进网格。
  bool get exploreBanner => _flag('exploreBanner', true);
  bool get pureBlack => _flag('pureBlack', true);
  bool get blurCoversButton => _flag('blurCoversButton', false);
  String get blurCoversLaunch => switch (_settings['blurCoversLaunch']) {
    final String mode when coverBlurLaunchModes.containsKey(mode) => mode,
    _ => _flag('blurCoversOnLaunch', false) ? 'all' : 'off',
  };
  bool get blurAllCovers => _flag('blurAllCovers', true);
  bool get hongguoAutoUpdate => _flag('hongguoAutoUpdate', true);
  bool get autoExport => _flag('exportAfterDownload', false);
  bool get deleteAfterAutoExport => _flag('deleteAfterAutoExport', false);
  bool get deleteAfterManualExport => _flag('deleteAfterManualExport', false);

  /// 当前站源。存的是哪个 id 就用哪个 id。
  ///
  /// 模块红果（`hongguo`）与 JS 沙箱的官方源（`js:hongguo`）内容同源，但对
  /// 用户是两个独立站源，各自都能被明确选中。以前这里会把模块红果改写成脚
  /// 本源，结果是在源菜单里点模块红果后 id 被悄悄换成脚本源，看起来「点了
  /// 没反应、发现页没变化」。默认值只决定「还没选过时落哪个」，不覆盖选择。
  String get source {
    if (locked) return '';
    final available = sources;
    bool has(String id) => available.any((site) => site.id == id);
    final value = _userSettings['source'];
    if (value is String && value.isNotEmpty && has(value)) return value;
    // 没选过站源时优先落在 JS 沙箱的官方免费短剧：它是内置源，分类、搜索、
    // 推荐、追剧都最完整，而且不依赖商店模块是否安装。
    if (has(_preferredSource)) return _preferredSource;
    // 脚本源还没装上（或用户删了脚本）时退回模块红果，再不行用列表首个。
    if (has(hongguoSourceId)) return hongguoSourceId;
    return available.firstOrNull?.id ?? '';
  }

  DownloadPreferences get downloadPreferences {
    if (locked) return const DownloadPreferences();
    try {
      return DownloadPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['downloadPreferences'] as Map),
      );
    } catch (_) {
      return const DownloadPreferences();
    }
  }

  PlaybackPreferences get playbackPreferences {
    if (locked) return const PlaybackPreferences();
    try {
      return PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['playback'] as Map),
      );
    } catch (_) {
      return const PlaybackPreferences();
    }
  }

  List<String> get recentSearches {
    if (locked) return const [];
    return _list(
      _userSettings['recentSearches'],
    ).whereType<String>().take(20).toList();
  }

  // ---- 按剧独立记忆的跳过片头片尾（#344，从 guoappxpx 移植）----

  Map<String, Map<String, int>> _cleanDramaSkips(Object? raw) {
    final cleaned = <String, Map<String, int>>{};
    if (raw is! Map) return cleaned;
    for (final entry in raw.entries) {
      if (cleaned.length >= dramaSkipMaxEntries) break;
      final key = entry.key;
      final value = entry.value;
      if (key is! String || key.isEmpty || value is! Map) continue;
      // 空的区间也要留着：它表示「这部剧明确不跳过」，用来压过全局默认值。
      final range = DramaSkipRange.fromJson(Map<String, dynamic>.from(value));
      cleaned[key] = range.toJson();
    }
    return cleaned;
  }

  Map<String, int> _cleanSkipRange(Object? raw) => raw is Map
      ? DramaSkipRange.fromJson(Map<String, dynamic>.from(raw)).toJson()
      : DramaSkipRange.none.toJson();

  /// 全局默认跳过区间：只对还没单独设置过的剧生效。
  DramaSkipRange get dramaSkipDefault {
    if (locked) return DramaSkipRange.none;
    final raw = _userSettings['dramaSkipDefault'];
    if (raw is! Map) return DramaSkipRange.none;
    try {
      return DramaSkipRange.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return DramaSkipRange.none;
    }
  }

  Future<void> setDramaSkipDefault(DramaSkipRange range) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final settings = {
        ..._userSettings,
        'dramaSkipDefault': range.normalized().toJson(),
      };
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify();
    });
  }

  DramaSkipRange dramaSkip(String dramaId) {
    if (locked || dramaId.isEmpty) return DramaSkipRange.none;
    final raw = _userSettings['dramaSkips'];
    if (raw is! Map) return dramaSkipDefault;
    final entry = raw[dramaId];
    if (entry is! Map) return dramaSkipDefault;
    try {
      return DramaSkipRange.fromJson(Map<String, dynamic>.from(entry));
    } catch (_) {
      return dramaSkipDefault;
    }
  }

  Future<void> setDramaSkip(String dramaId, DramaSkipRange range) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError('当前用户已变更，请重试');
      if (dramaId.isEmpty) return;
      final clean = range.normalized();
      final next = <String, Map<String, int>>{};
      // 空区间也写进去：它是「这部剧不跳过」的显式记录，否则会退回全局默认值。
      next[dramaId] = clean.toJson();
      final existing = _cleanDramaSkips(_userSettings['dramaSkips']);
      for (final entry in existing.entries) {
        if (entry.key == dramaId) continue;
        if (next.length >= dramaSkipMaxEntries) break;
        next[entry.key] = entry.value;
      }
      final settings = {..._userSettings, 'dramaSkips': next};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify();
    });
  }

  Future<void> _saveSettings(Map<String, Object?> settings) async {
    await _write(_settingsFile, settings);
    _settings = settings;
    SourceSite.arrange(sourceOrder);
    _notify();
  }

  Future<void> _setting(String key, Object value) =>
      _queue(() => _saveSettings({..._settings, key: value}));

  Future<void> _userSetting(String key, Object value) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final settings = {..._userSettings, key: value};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify();
    });
  }

  Future<void> rememberSearch(String text) {
    final query = text.trim();
    if (query.isEmpty || query.runes.length > 80) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final entries = [
        query,
        ...recentSearches.where(
          (entry) => normalizedSearchText(entry) != normalizedSearchText(query),
        ),
      ].take(20).toList();
      final settings = {..._userSettings, 'recentSearches': entries};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final key = recentSearchKey(query);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxUpdated = _syncMeta.searchUpdatedAt.values.fold(
        _syncMeta.searchClearedAt,
        (prev, value) => value > prev ? value : prev,
      );
      final updatedAt = nowMs > maxUpdated ? nowMs : maxUpdated + 1;
      final searchUpdated = Map<String, int>.of(_syncMeta.searchUpdatedAt);
      final searchDeleted = Map<String, int>.of(_syncMeta.searchDeletedAt);
      searchUpdated[key] = updatedAt;
      searchDeleted.remove(key);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          searchUpdatedAt: searchUpdated,
          searchDeletedAt: searchDeleted,
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> clearRecentSearches() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) {
        throw StateError('当前用户已变更，请重试');
      }
      final settings = {..._userSettings, 'recentSearches': const <String>[]};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxExisting = _syncMeta.searchUpdatedAt.values.fold(
        _syncMeta.searchClearedAt,
        (prev, value) => value > prev ? value : prev,
      );
      final clearedAt = nowMs > maxExisting ? nowMs : maxExisting + 1;
      await _saveSyncMeta(
        _syncMeta.copyWith(
          searchUpdatedAt: const {},
          searchDeletedAt: const {},
          searchClearedAt: clearedAt,
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> forgetSearch(String query) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) {
        throw StateError('当前用户已变更，请重试');
      }
      final current = recentSearches;
      final entries = [
        for (final entry in current)
          if (entry != query) entry,
      ];
      if (entries.length == current.length) return;
      final settings = {..._userSettings, 'recentSearches': entries};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final trimmed = query.trim();
      if (trimmed.isNotEmpty) {
        final key = recentSearchKey(trimmed);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final searchUpdated = Map<String, int>.of(_syncMeta.searchUpdatedAt);
        final searchDeleted = Map<String, int>.of(_syncMeta.searchDeletedAt);
        final prevAt = searchUpdated.remove(key) ?? 0;
        searchDeleted[key] = nowMs > prevAt ? nowMs : prevAt + 1;
        await _saveSyncMeta(
          _syncMeta.copyWith(
            searchUpdatedAt: searchUpdated,
            searchDeletedAt: searchDeleted,
          ),
        );
      }
      _notify();
      _notifySync();
    });
  }

  Future<void> setForceLogin(bool value) => _queue(() async {
    _requireAdmin();
    await _saveUsers(_profiles, _current, value);
    _forceLogin = value;
    _notify();
  });

  Future<void> setSource(String value) {
    if (!allowsSource(value)) {
      return Future.error(StateError('当前用户没有此站源权限'));
    }
    return _userSetting('source', value);
  }

  Future<void> setDisplayMode(String value) => _displayModes.contains(value)
      ? _setting('displayMode', value)
      : Future.value();
  Future<void> setThemeMode(String value) => _themeModes.contains(value)
      ? _setting('themeMode', value)
      : Future.value();
  Future<void> setIncognitoBrowse(String value) =>
      _incognitoModes.contains(value)
      ? _setting('incognitoBrowse', value)
      : Future.value();
  Future<void> setFollowSystemColor(bool value) =>
      _setting('followSystemColor', value);
  Future<void> setGlassDock(bool value) => _setting('glassDock', value);
  Future<void> setHomeLayout(String value) =>
      _setting('homeLayout', value == 'xiaoguo' ? 'xiaoguo' : 'tangguo');
  Future<void> setThemeColor(ThemeColor value) =>
      _setting('themeColor', value.name);
  Future<void> setSideBarExpanded(bool value) => _queue(() async {
    await preferences.setBool('sideBarExpanded', value);
    _notify();
  });
  Future<void> setModulesMovedHintShown(bool value) => _queue(() async {
    await preferences.setBool('modulesMovedHintShown', value);
    _notify();
  });
  Future<void> setPlayerWide(bool value) => _queue(() async {
    await preferences.setBool('playerWide', value);
    _notify();
  });
  Future<void> setPlayerVolume(double value) =>
      _queue(() => preferences.setDouble('playerVolume', value));
  Future<void> setMiniWindow(
    ({double left, double top, double extent}) value,
  ) => _queue(
    () => preferences.setString(
      'miniWindow',
      '${value.left},${value.top},${value.extent}',
    ),
  );
  Future<void> setTelevisionKeyboard(bool value) =>
      _setting('televisionKeyboard', value);
  Future<void> setTelevisionRecommend(bool value) =>
      _setting('televisionRecommend', value);
  Future<void> setRecommendTab(bool value) => _setting('recommendTab', value);
  Future<void> setSearchAllSources(bool value) =>
      _setting('searchAllSources', value);
  Future<void> setHistoryTab(bool value) => _setting('historyTab', value);
  Future<void> setExploreBanner(bool value) => _setting('exploreBanner', value);
  Future<void> setPureBlack(bool value) => _setting('pureBlack', value);
  Future<void> setBlurCoversButton(bool value) =>
      _setting('blurCoversButton', value);
  Future<void> setBlurCoversLaunch(String value) =>
      coverBlurLaunchModes.containsKey(value)
      ? _setting('blurCoversLaunch', value)
      : Future.value();
  Future<void> setBlurAllCovers(bool value) => _setting('blurAllCovers', value);
  Future<void> setHongguoAutoUpdate(bool value) =>
      _setting('hongguoAutoUpdate', value);
  Future<void> setAutoExport(bool value) =>
      _setting('exportAfterDownload', value);
  Future<void> setDeleteAfterAutoExport(bool value) =>
      _setting('deleteAfterAutoExport', value);
  Future<void> setDeleteAfterManualExport(bool value) =>
      _setting('deleteAfterManualExport', value);
  Future<void> setPlaybackPreferences(PlaybackPreferences value) {
    PlaybackPreferences.fromJson(value.toJson());
    return _userSetting('playback', value.toJson());
  }

  /// 队列式更新播放偏好：连拨开关时每次基于最新值 copyWith，避免互相冲掉。
  Future<void> updatePlaybackPreferences(
    PlaybackPreferences Function(PlaybackPreferences current) update,
  ) => setPlaybackPreferences(update(playbackPreferences));

  Future<void> setDownloadPreferences(DownloadPreferences value) {
    DownloadPreferences.fromJson(value.toJson());
    return _userSetting('downloadPreferences', value.toJson());
  }

  Future<void> _saveStates(Map<String, FollowState> states) async {
    await _write(_userFile(_current, 'followStates'), {
      for (final entry in states.entries) entry.key: entry.value.toJson(),
    });
    _followStates
      ..clear()
      ..addAll(states);
  }

  Future<void> _saveFavorites(Map<String, Drama> favorites) async {
    await _write(_userFile(_current, 'favorites'), [
      for (final drama in favorites.values) drama.toJson(),
    ]);
    _favorites
      ..clear()
      ..addAll(favorites);
  }

  Future<void> _saveHistory(Iterable<WatchEntry> entries) async {
    final rows = entries.toList();
    await _write(_userFile(_current, 'history'), [
      for (final entry in rows) entry.toJson(),
    ]);
    _history
      ..clear()
      ..addEntries(rows.map((entry) => MapEntry(entry.drama.id, entry)));
  }

  Set<String> get _activeSearchKeys => {
    for (final entry in recentSearches)
      if (entry.trim().isNotEmpty) recentSearchKey(entry),
  };

  Future<void> _saveSyncMeta(SyncMeta meta) async {
    final pruned = meta.prune(
      activeFavoriteIds: _favorites.keys.toSet(),
      activeSearchKeys: _activeSearchKeys,
    );
    await _write(_userFile(_current, 'syncMeta'), pruned.toJson());
    _syncMeta = pruned;
  }

  Future<void> toggleFavorite(Drama drama) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(drama.source) || epoch != _epoch) return;
      final entries = Map.of(_favorites);
      final states = Map.of(_followStates);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt);
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      if (entries.containsKey(drama.id)) {
        entries.remove(drama.id);
        states.remove(drama.id);
        favUpdated.remove(drama.id);
        favDeleted[drama.id] = nowMs;
      } else {
        if (entries.length >= 20000) throw StateError('追剧数量已达上限，请先整理追剧');
        entries[drama.id] = drama;
        states[drama.id] = FollowState.initial(drama);
        favUpdated[drama.id] = nowMs;
        favDeleted.remove(drama.id);
      }
      await _saveStates(states);
      await _saveFavorites(entries);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> removeFavorites(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_favorites[id] case final drama? when allowsSource(drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt)
        ..removeWhere((id, _) => removed.contains(id));
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      for (final id in removed) {
        favDeleted[id] = nowMs;
      }
      await _saveStates(
        Map.of(_followStates)..removeWhere((id, _) => removed.contains(id)),
      );
      await _saveFavorites(
        Map.of(_favorites)..removeWhere((id, _) => removed.contains(id)),
      );
      await _saveSyncMeta(
        _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> markUpdatesRead(String id) {
    final epoch = _epoch;
    return _queue(() async {
      if (!isFavorite(id) || epoch != _epoch) return;
      await _saveStates(
        Map.of(_followStates)..[id] = _followStates[id]!.markRead(),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> markSeriesSeasonRead(String id, String seasonId) {
    final epoch = _epoch;
    return _queue(() async {
      if (!isFavorite(id) || epoch != _epoch) return;
      final current = _followStates[id]!;
      final updated = current.markSeriesSeasonRead(seasonId);
      if (identical(current, updated)) return;
      await _saveStates(Map.of(_followStates)..[id] = updated);
      _notify();
      _notifySync();
    });
  }

  Future<void> saveWatch(WatchEntry entry, {bool quiet = false}) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(entry.drama.source) || epoch != _epoch) return;
      final id = entry.drama.id;
      final latest = _history.values.firstOrNull;
      final previous = _history[id]?.drama;
      final current = previous == null
          ? entry
          : WatchEntry(
              drama: previous.merge(entry.drama),
              episode: entry.episode,
              position: entry.position,
              duration: entry.duration,
              updatedAt: entry.updatedAt,
            );
      final sorted = [
        for (final other in _history.values)
          if (other.drama.id != id) other,
        current,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      await _saveHistory(sorted.take(300));
      if (_syncMeta.historyDeletedAt.containsKey(id)) {
        final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt)
          ..remove(id);
        await _saveSyncMeta(
          _syncMeta.copyWith(historyDeletedAt: historyDeleted),
        );
      }
      var changed =
          !quiet ||
          latest == null ||
          latest.drama.id != id ||
          latest.episode != current.episode ||
          jsonEncode(latest.drama) != jsonEncode(current.drama);
      if (_followStates[id] case final following?) {
        final state = following.observe(current.drama);
        if (jsonEncode(state) != jsonEncode(following)) {
          await _saveStates(Map.of(_followStates)..[id] = state);
          changed = true;
        }
        final favorite = _favorites[id]!;
        final merged = favorite.merge(current.drama);
        if (jsonEncode(merged) != jsonEncode(favorite)) {
          await _saveFavorites(Map.of(_favorites)..[id] = merged);
          changed = true;
        }
      }
      if (changed) _notify();
      _notifySync(SyncChange.progress);
    });
  }

  Future<void> clearHistory() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final clearedAt = nowMs > _syncMeta.historyClearedAt
          ? nowMs
          : _syncMeta.historyClearedAt;
      await _saveHistory(const []);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          historyClearedAt: clearedAt,
          historyDeletedAt: const {},
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> removeHistory(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_history[id] case final entry?
              when allowsSource(entry.drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt);
      for (final id in removed) {
        historyDeleted[id] = nowMs;
      }
      await _saveHistory(
        _history.values.where((entry) => !removed.contains(entry.drama.id)),
      );
      await _saveSyncMeta(_syncMeta.copyWith(historyDeletedAt: historyDeleted));
      _notify();
      _notifySync();
    });
  }

  Future<void> refreshDrama(Drama drama) => refreshDramas([drama]);

  Future<void> refreshDramas(Iterable<Drama> dramas) {
    final epoch = _epoch;
    final updates = dramas.toList();
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final favorites = Map.of(_favorites);
      final history = Map.of(_history);
      final states = Map.of(_followStates);
      var favoritesChanged = false, historyChanged = false;
      for (final drama in updates) {
        if (!allowsSource(drama.source)) continue;
        if (favorites[drama.id] case final favorite?) {
          final merged = favorite.merge(drama);
          if (jsonEncode(merged) != jsonEncode(favorite)) {
            favorites[drama.id] = merged;
            favoritesChanged = true;
          }
          states[drama.id] = states[drama.id]!.observe(merged);
        }
        if (history[drama.id] case final watched?) {
          final merged = watched.drama.merge(drama);
          if (jsonEncode(merged) != jsonEncode(watched.drama)) {
            history[drama.id] = WatchEntry(
              drama: merged,
              episode: watched.episode,
              position: watched.position,
              duration: watched.duration,
              updatedAt: watched.updatedAt,
            );
            historyChanged = true;
          }
        }
      }
      final candidates = <String, Drama>{
        for (final entry in history.values) entry.drama.id: entry.drama,
        ...favorites,
        for (final drama in updates)
          if (allowsSource(drama.source)) drama.id: drama,
      };
      for (final state in states.values) {
        for (final notice in state.seriesSeasons.values) {
          candidates.putIfAbsent(
            notice.id,
            () => Drama(
              id: notice.id,
              source: hongguoSourceId,
              sourceId: notice.id.substring(hongguoSourceId.length + 1),
              title: notice.title,
            ),
          );
        }
      }
      final favoriteIds = favorites.keys.toSet();
      for (final favorite in favorites.values) {
        if (favorite.source != hongguoSourceId || states[favorite.id] == null) {
          continue;
        }
        states[favorite.id] = observeHongguoSeriesSeasons(
          anchor: favorite,
          state: states[favorite.id]!,
          candidates: candidates.values,
          favoriteIds: favoriteIds,
        );
      }
      final statesChanged = jsonEncode(states) != jsonEncode(_followStates);
      if (!favoritesChanged && !historyChanged && !statesChanged) return;
      if (statesChanged) await _saveStates(states);
      if (favoritesChanged) await _saveFavorites(favorites);
      if (historyChanged) await _saveHistory(history.values);
      _notify();
      _notifySync(SyncChange.deferred);
    });
  }

  Future<void> waitForPendingWrites() => _writes.catchError((Object _) {});

  MusicSyncData _exportMusicSyncData() {
    List<LxMusicSource> sources() {
      final raw = preferences.getString('music.lx.sources');
      if (raw == null || raw.isEmpty) return const [];
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) return const [];
        return [
          for (final row in decoded)
            if (LxMusicSource.fromJson(row) case final source?) source,
        ];
      } catch (_) {
        return const [];
      }
    }

    List<MusicPlaylist> playlists(String key) {
      final raw = preferences.getString(key);
      if (raw == null || raw.isEmpty) return const [];
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) return const [];
        return [
          for (final row in decoded)
            if (MusicPlaylist.fromJson(row) case final playlist?) playlist,
        ];
      } catch (_) {
        return const [];
      }
    }

    List<MusicSong> recent(String key) {
      final raw = preferences.getString(key);
      if (raw == null || raw.isEmpty) return const [];
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) return const [];
        return [
          for (final row in decoded)
            if (MusicSong.fromJson(row) case final song?) song,
        ];
      } catch (_) {
        return const [];
      }
    }

    final success = <String, List<String>>{};
    final rawSuccess = preferences.getString('music.source.success');
    if (rawSuccess != null && rawSuccess.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSuccess);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final value = entry.value;
            if (value is! List) continue;
            final list = [
              for (final item in value)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ];
            if (list.isNotEmpty) success['${entry.key}'] = list;
          }
        }
      } catch (_) {}
    }
    final prefix = profile.id == 'default' ? '' : 'profile.${profile.id}.';
    final quality = preferences.getString('music.quality') ?? '128k';
    return MusicSyncData(
      sources: sources(),
      quality: musicQualityOrder.contains(quality) ? quality : '128k',
      sourceMode: parseMusicSourceSwitchMode(
        preferences.getString('music.source.mode'),
      ),
      manualSourceId: preferences.getString('music.source.manual') ?? '',
      sourceSuccess: success,
      coverMode: parseMusicCoverDisplayMode(
        preferences.getString('music.cover.mode'),
      ),
      playlists: playlists('${prefix}music.playlists'),
      recent: recent('${prefix}music.recent'),
      settingsUpdatedAt: preferences.getInt('music.sync.settingsAt') ?? 0,
    );
  }

  Future<void> _installMusicSyncData(MusicSyncData music) async {
    final prefix = profile.id == 'default' ? '' : 'profile.${profile.id}.';
    await preferences.setString(
      'music.lx.sources',
      jsonEncode([for (final source in music.sources) source.toJson()]),
    );
    await preferences.setString('music.quality', music.quality);
    await preferences.setString('music.source.mode', music.sourceMode.name);
    await preferences.setString('music.source.manual', music.manualSourceId);
    await preferences.setString('music.cover.mode', music.coverMode.name);
    await preferences.setString(
      'music.source.success',
      jsonEncode({
        for (final entry in music.sourceSuccess.entries)
          entry.key: List<String>.of(entry.value),
      }),
    );
    await preferences.setInt('music.sync.settingsAt', music.settingsUpdatedAt);
    await preferences.setString(
      '${prefix}music.playlists',
      jsonEncode([for (final playlist in music.playlists) playlist.toJson()]),
    );
    await preferences.setString(
      '${prefix}music.recent',
      jsonEncode([for (final song in music.recent) song.toJson()]),
    );
  }

  Future<SyncSnapshot> exportSyncSnapshot() async {
    await waitForPendingWrites();
    if (locked) throw StateError('当前用户已锁定，无法同步');
    final history = _history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return SyncSnapshot(
      history: history,
      favorites: _favorites.values.toList(),
      followStates: Map<String, FollowState>.of(_followStates),
      recentSearches: recentSearches,
      meta: _syncMeta,
      music: _exportMusicSyncData(),
      updatedAt: DateTime.now(),
    );
  }

  Future<bool> applySyncSnapshot(
    SyncSnapshot snapshot, {
    required int epoch,
    bool Function()? stillCurrent,
  }) async {
    var applied = false;
    await _queue(() async {
      if (locked || epoch != _epoch || stillCurrent?.call() == false) return;
      final favorites = {
        for (final drama in snapshot.favorites) drama.id: drama,
      };
      final states = <String, FollowState>{
        for (final drama in snapshot.favorites)
          drama.id:
              snapshot.followStates[drama.id] ?? FollowState.initial(drama),
      };
      final history = snapshot.history.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final searches = snapshot.recentSearches
          .take(webDavMaxRecentSearches)
          .toList();
      final activeSearchKeys = {
        for (final entry in searches)
          if (entry.trim().isNotEmpty) recentSearchKey(entry),
      };
      final prunedMeta = snapshot.meta.prune(
        activeFavoriteIds: favorites.keys.toSet(),
        activeSearchKeys: activeSearchKeys,
      );
      final nextUserSettings = {..._userSettings, 'recentSearches': searches};
      await _write(_userFile(_current, 'favorites'), [
        for (final drama in favorites.values) drama.toJson(),
      ]);
      await _write(_userFile(_current, 'followStates'), {
        for (final entry in states.entries) entry.key: entry.value.toJson(),
      });
      await _write(_userFile(_current, 'history'), [
        for (final entry in history.take(webDavMaxHistory)) entry.toJson(),
      ]);
      await _write(_userFile(_current, 'settings'), nextUserSettings);
      await _write(_userFile(_current, 'syncMeta'), prunedMeta.toJson());
      _favorites
        ..clear()
        ..addAll(favorites);
      _followStates
        ..clear()
        ..addAll(states);
      _history
        ..clear()
        ..addEntries(
          history
              .take(webDavMaxHistory)
              .map((entry) => MapEntry(entry.drama.id, entry)),
        );
      _userSettings = nextUserSettings;
      _syncMeta = prunedMeta;
      await _installMusicSyncData(snapshot.music);
      applied = true;
      _notify();
    });
    return applied;
  }

  void _requireAdmin() {
    if (locked || !profile.admin) throw StateError('仅管理员可以修改此设置');
  }

  Future<void> _checkPin(LocalProfile target, String pin) async {
    if (DateTime.now().isBefore(_retryAfter)) {
      throw StateError('密码输入过于频繁，请稍后再试');
    }
    if (!await checkProfilePin(target, pin)) {
      _failures++;
      if (_failures >= 3) {
        _retryAfter = DateTime.now().add(
          Duration(seconds: (_failures * 2).clamp(0, 30)),
        );
      }
      throw StateError('密码不正确');
    }
    _failures = 0;
  }

  Future<void> _saveUsers(
    List<LocalProfile> profiles,
    String active,
    bool? forceLogin,
  ) => _write(_usersFile, {
    'profiles': [for (final profile in profiles) profile.toJson()],
    'active': active,
    'forceLogin': ?forceLogin,
  });

  Future<void> switchProfile(String id, {String pin = ''}) => _queue(() async {
    if (_configurationError != null) throw StateError(_configurationError!);
    final target = _profiles.firstWhere((profile) => profile.id == id);
    await _checkPin(target, pin);
    await _saveUsers(_profiles, id, _forceLogin);
    _current = id;
    _locked = false;
    try {
      await _loadUser();
    } on FileSystemException catch (error) {
      DiaryService.add('[存储] 读写本地记录失败，原有记录已保留：$error');
      _block(_unreadable);
    }
    _epoch++;
    _notify();
  });
  void lock() {
    if (!profile.protected) return;
    _locked = true;
    _epoch++;
    _notify();
  }

  Future<void> saveProfile({
    String? id,
    required String name,
    required List<String> sources,
    required bool download,
    String? pin,
  }) => _queue(() async {
    _requireAdmin();
    final old = _profiles.where((profile) => profile.id == id).firstOrNull;
    final targetId = old?.id ?? randomProfileToken();
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 40) {
      throw StateError('用户名需要 1 至 40 个字符');
    }
    if (sources.any((source) => !validSourceId(source))) {
      throw StateError('站源无效');
    }
    if (targetId != 'default' &&
        !_profiles.firstWhere((profile) => profile.admin).protected) {
      throw StateError('请先为管理员设置密码，再创建或修改其他用户');
    }
    if (old == null && _profiles.length >= 20) {
      throw StateError('最多支持 20 个本地用户');
    }
    var salt = old?.salt ?? '', hash = old?.pinHash ?? '';
    if (pin != null) {
      if (pin.isEmpty) {
        if (targetId == 'default' && _profiles.length > 1) {
          throw StateError('存在其他用户时不能取消管理员密码');
        }
        salt = '';
        hash = '';
      } else {
        if (pin.length < 6 || pin.length > 128) {
          throw StateError('密码需要 6 至 128 个字符');
        }
        salt = randomProfileToken();
        hash = await _pinHasher(pin, salt);
      }
    }
    _requireAdmin();
    final updated = LocalProfile(
      id: targetId,
      name: cleanName,
      admin: targetId == 'default',
      sources: sources.toSet().toList(),
      download: download,
      salt: salt,
      pinHash: hash,
    );
    final profiles =
        [
          for (final profile in _profiles)
            if (profile.id != targetId) profile,
          updated,
        ]..sort(
          (a, b) => a.admin
              ? -1
              : b.admin
              ? 1
              : a.name.compareTo(b.name),
        );
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    _notify();
  });
  Future<void> deleteProfile(String id) => _queue(() async {
    _requireAdmin();
    if (id == 'default') throw StateError('不能删除管理员');
    final profiles = _profiles.where((profile) => profile.id != id).toList();
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    await files.remove('users/$id').catchError((Object _) {});
    _notify();
  });

  Future<String> exportBackup({
    Iterable<String> modules = const [],
    Map<String, Object?> extras = const {},
  }) async {
    await _writes.catchError((Object _) {});
    _requireAdmin();
    final libraries = <String, Object?>{};
    for (final profile in _profiles) {
      Future<Object?> read(String name) =>
          _readFile(_userFile(profile.id, name));
      final settings = _map(await read('settings'));
      final favorites = _list(await read('favorites'));
      final ids = {
        for (final row in favorites)
          if (row is Map) row['id'],
      };
      libraries[profile.id] = {
        'history': _list(await read('history')),
        'favorites': favorites,
        'followStates': _map(await read('followStates'))
          ..removeWhere((id, _) => !ids.contains(id)),
        'source': settings['source'] is String ? settings['source'] : '',
        'playback': _map(settings['playback']),
        'downloadPreferences': _map(settings['downloadPreferences']),
        'recentSearches': _list(settings['recentSearches']),
        'dramaSkips': _cleanDramaSkips(settings['dramaSkips']),
        'dramaSkipDefault': _cleanSkipRange(settings['dramaSkipDefault']),
      };
    }
    final content = jsonEncode({
      'schema': 1,
      'app': 'zhenguojian',
      'profiles': _profiles.map((profile) => profile.toJson()).toList(),
      'displayMode': displayMode,
      'themeMode': themeMode,
      'followSystemColor': followSystemColor,
      'themeColor': themeColor.name,
      'pureBlack': pureBlack,
      'exploreBanner': exploreBanner,
      'blurCoversButton': blurCoversButton,
      'blurCoversLaunch': blurCoversLaunch,
      'blurAllCovers': blurAllCovers,
      'forceLogin': forceLogin,
      'exportAfterDownload': autoExport,
      'deleteAfterAutoExport': deleteAfterAutoExport,
      'deleteAfterManualExport': deleteAfterManualExport,
      'televisionKeyboard': televisionKeyboard,
      'televisionRecommend': televisionRecommend,
      'recommendTab': recommendTab,
      'sourceSwitches': _map(_settings['sourceSwitches']),
      'sourceOrder': sourceOrder,
      'sourceLayout': _map(_settings['sourceLayout']),
      'modules': modules.where(validSourceId).toSet().toList(),
      'libraries': libraries,
      // 设置整份带走（外观 / 无痕 / 站源自定义源缓存等），以后新增的
      // 设置项不必再改一次备份字段。
      'settings': _settings,
      'preferences': {
        for (final key in _backupPreferences)
          if (preferences.get(key) case final Object value) key: value,
      },
      'music': _exportMusicBackup(),
      ...extras,
    });
    if (utf8.encode(content).length > backupSizeLimit) {
      throw StateError('备份超过 16 MiB 保存上限，请先整理记录或减少模块；尚未写出备份文件');
    }
    validateBackup(content);
    return content;
  }

  Map<String, Object?> _exportMusicBackup() {
    String read(String key, String fallback) {
      final value = preferences.getString(key);
      return value ?? fallback;
    }

    final profiles = <String, Object?>{};
    for (final profile in _profiles) {
      final prefix = profile.id == 'default' ? '' : 'profile.${profile.id}.';
      profiles[profile.id] = {
        'playlists': read('${prefix}music.playlists', '[]'),
        'recent': read('${prefix}music.recent', '[]'),
      };
    }
    return {
      'version': 1,
      'sources': read('music.lx.sources', '[]'),
      'quality': read('music.quality', '128k'),
      'switchMode': read('music.source.mode', 'rotate'),
      'manualSource': read('music.source.manual', ''),
      'sourceSuccess': read('music.source.success', '{}'),
      'coverMode': read('music.cover.mode', 'coverAndLyrics'),
      'settingsUpdatedAt': preferences.getInt('music.sync.settingsAt') ?? 0,
      'profiles': profiles,
    };
  }

  Future<void> _installMusicBackup(Map<dynamic, dynamic> music) async {
    Future<void> put(String key, Object? value) async {
      if (value is String) {
        await preferences.setString(key, value);
      }
    }

    await put('music.lx.sources', music['sources']);
    await put('music.quality', music['quality']);
    await put('music.source.mode', music['switchMode']);
    await put('music.source.manual', music['manualSource']);
    await put('music.source.success', music['sourceSuccess']);
    await put(
      'music.cover.mode',
      music['coverMode'] is String ? music['coverMode'] : 'coverAndLyrics',
    );
    final updatedAt = music['settingsUpdatedAt'];
    if (updatedAt is num) {
      await preferences.setInt('music.sync.settingsAt', updatedAt.toInt());
    }
    final profiles = music['profiles'];
    if (profiles is! Map) return;
    for (final profile in _profiles) {
      final data = profiles[profile.id];
      final prefix = profile.id == 'default' ? '' : 'profile.${profile.id}.';
      if (data is! Map) {
        await preferences.remove('${prefix}music.playlists');
        await preferences.remove('${prefix}music.recent');
        continue;
      }
      await put('${prefix}music.playlists', data['playlists']);
      await put('${prefix}music.recent', data['recent']);
    }
  }

  Map<String, dynamic> validateBackup(String content) {
    if (utf8.encode(content).length > backupSizeLimit) {
      throw const FormatException('备份文件过大');
    }
    final data = jsonDecode(content) as Map<String, dynamic>;
    if (data['schema'] != 1 || data['app'] != 'zhenguojian') {
      throw const FormatException('不支持的备份格式');
    }
    final profiles = _readProfiles(data['profiles']);
    if (data.containsKey('themeMode') &&
        !_themeModes.contains(data['themeMode'])) {
      throw const FormatException('备份主题设置无效');
    }
    if (data.containsKey('followSystemColor') &&
            data['followSystemColor'] is! bool ||
        data.containsKey('themeColor') &&
            ThemeColor.byName(data['themeColor']) == null) {
      throw const FormatException('备份主题色设置无效');
    }
    if (data.containsKey('blurCoversLaunch') &&
        !coverBlurLaunchModes.containsKey(data['blurCoversLaunch'])) {
      throw const FormatException('备份封面模糊设置无效');
    }
    if (data.containsKey('forceLogin') && data['forceLogin'] is! bool) {
      throw const FormatException('备份登录设置无效');
    }
    if (_backupFlags.any(
      (key) => data.containsKey(key) && data[key] is! bool,
    )) {
      throw const FormatException('备份设置无效');
    }
    if (data['sourceSwitches'] case final Object switches) {
      if (switches is! Map ||
          switches.length > 1000 ||
          switches.entries.any(
            (entry) =>
                entry.key is! String ||
                !validStoredSourceId(entry.key as String) ||
                entry.value is! bool,
          )) {
        throw const FormatException('备份站源设置无效');
      }
    }
    if (data['sourceOrder'] case final Object order) {
      if (order is! List ||
          order.length > 1000 ||
          order.any((id) => id is! String || !validStoredSourceId(id))) {
        throw const FormatException('备份站源顺序无效');
      }
    }
    if (data['modules'] case final Object modules) {
      if (modules is! List ||
          modules.length > 100 ||
          modules.any((id) => id is! String || !validSourceId(id))) {
        throw const FormatException('备份模块列表无效');
      }
    }
    if (data['sourceLayout'] case final Object layout) {
      if (layout is! Map) {
        throw const FormatException('备份站源分组无效');
      }
      bool stringMap(Object? value, int limit) =>
          value == null ||
          (value is Map &&
              value.length <= limit &&
              value.entries.every(
                (entry) => entry.key is String && entry.value is String,
              ));
      bool stringList(Object? value, int limit) =>
          value == null ||
          (value is List &&
              value.length <= limit &&
              value.every((item) => item is String));
      if (!stringMap(layout['names'], 500) ||
          !stringMap(layout['assignments'], 5000) ||
          !stringList(layout['order'], 500) ||
          !stringList(layout['collapsed'], 500)) {
        throw const FormatException('备份站源分组无效');
      }
    }
    if (data['settings'] case final Object settings) {
      if (settings is! Map ||
          settings.length > 200 ||
          settings.entries.any((entry) => entry.key is! String)) {
        throw const FormatException('备份设置无效');
      }
      final custom = settings['customSources'];
      if (custom != null && custom is! String) {
        throw const FormatException('备份自定义XBPQ无效');
      }
    }
    if (data['preferences'] case final Object preferences) {
      if (preferences is! Map ||
          preferences.entries.any(
            (entry) => entry.key is! String || !_knownPreference(entry),
          )) {
        throw const FormatException('备份偏好设置无效');
      }
    }
    if (data['customSources'] case final Object customSources) {
      if (customSources is! String || customSources.length > backupSizeLimit) {
        throw const FormatException('备份自定义XBPQ无效');
      }
    }
    for (final name in const ['jsSources', 'pySources']) {
      if (data[name] case final Object section) {
        if (section is! Map ||
            section['archive'] is! String ||
            (section['active'] is! String && section['active'] != null)) {
          throw const FormatException('备份脚本源无效');
        }
        final archive = section['archive'] as String;
        if (archive.isEmpty ||
            archive.length > backupSizeLimit ||
            !_base64Decodes(archive)) {
          throw const FormatException('备份脚本源损坏');
        }
      }
    }
    if (data['moduleArchive'] case final Object archive) {
      if (archive is! String ||
          archive.isEmpty ||
          archive.length > backupSizeLimit ||
          !_base64Decodes(archive)) {
        throw const FormatException('备份模块包损坏');
      }
    }
    if (data['music'] case final Object music) {
      if (music is! Map) throw const FormatException('备份听歌数据无效');
      bool jsonList(Object? value) {
        if (value is! String || value.length > backupSizeLimit) return false;
        try {
          return jsonDecode(value) is List;
        } catch (_) {
          return false;
        }
      }

      bool jsonMap(Object? value) {
        if (value is! String || value.length > backupSizeLimit) return false;
        try {
          return jsonDecode(value) is Map;
        } catch (_) {
          return false;
        }
      }

      if (!jsonList(music['sources']) || !jsonMap(music['sourceSuccess'])) {
        throw const FormatException('备份听歌音源无效');
      }
      if (music['quality'] is! String ||
          !const [
            '128k',
            '320k',
            'flac',
            'flac24bit',
          ].contains(music['quality'])) {
        throw const FormatException('备份听歌音质无效');
      }
      if (music['switchMode'] is! String ||
          !const ['rotate', 'manual'].contains(music['switchMode'])) {
        throw const FormatException('备份听歌切源设置无效');
      }
      if (music['manualSource'] is! String ||
          music['settingsUpdatedAt'] is! int ||
          !const ['coverOnly', 'coverAndLyrics'].contains(music['coverMode'])) {
        throw const FormatException('备份听歌设置无效');
      }
      final musicProfiles = music['profiles'];
      if (musicProfiles is! Map || musicProfiles.length > 100) {
        throw const FormatException('备份听歌用户数据无效');
      }
      for (final entry in musicProfiles.entries) {
        if (entry.key is! String || entry.value is! Map) {
          throw const FormatException('备份听歌用户数据无效');
        }
        final library = entry.value as Map;
        if (!jsonList(library['playlists']) || !jsonList(library['recent'])) {
          throw const FormatException('备份听歌记录无效');
        }
      }
    }
    final libraries = data['libraries'] as Map;
    for (final profile in profiles) {
      final library = libraries[profile.id] as Map;
      final history = library['history'] as List,
          favorites = library['favorites'] as List;
      if (history.length > 300 || favorites.length > 20000) {
        throw const FormatException('备份记录过多');
      }
      for (final row in history) {
        WatchEntry.fromJson(Map<String, dynamic>.from(row as Map));
      }
      for (final row in favorites) {
        Drama.fromJson(Map<String, dynamic>.from(row as Map));
      }
      final states = library['followStates'] as Map? ?? {};
      final favoriteIds = favorites.map((row) => (row as Map)['id']).toSet();
      if (states.length > 20000 ||
          states.keys.any((id) => id is! String || !favoriteIds.contains(id))) {
        throw const FormatException('备份追剧状态无效');
      }
      for (final row in states.values) {
        FollowState.fromJson(Map<String, dynamic>.from(row as Map));
      }
      if (library['source'] is! String) {
        throw const FormatException('备份设置无效');
      }
      PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(library['playback'] as Map? ?? {}),
      );
      DownloadPreferences.fromJson(
        Map<String, dynamic>.from(library['downloadPreferences'] as Map? ?? {}),
      );
      final searches = library['recentSearches'] as List? ?? [];
      if (searches.length > 20 ||
          searches.any(
            (value) => value is! String || value.runes.length > 80,
          )) {
        throw const FormatException('备份搜索记录无效');
      }
    }
    return data;
  }

  static bool _knownPreference(MapEntry<dynamic, dynamic> entry) =>
      switch (entry.key) {
        'sideBarExpanded' || 'playerWide' => entry.value is bool,
        'playerVolume' => entry.value is num,
        'bossKey' => entry.value is String,
        // 未知键（更新版本写的）不拦，恢复时跳过即可。
        _ => true,
      };

  static bool _base64Decodes(String value) {
    try {
      base64Decode(value);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _installBackup(Map<String, dynamic> data) async {
    final profiles = _readProfiles(data['profiles']);
    final libraries = data['libraries'] as Map;
    final savedSettings = data['settings'];
    final contents = <String, Object?>{
      _settingsFile: {
        ..._settings,
        if (savedSettings is Map) ...Map<String, Object?>.from(savedSettings),
        'displayMode': _displayModes.contains(data['displayMode'])
            ? data['displayMode']
            : 'auto',
        if (data['themeMode'] case final String mode) 'themeMode': mode,
        if (data['followSystemColor'] case final bool follow)
          'followSystemColor': follow,
        if (ThemeColor.byName(data['themeColor']) case final color?)
          'themeColor': color.name,
        for (final key in _backupFlags)
          if (data[key] case final bool value) key: value,
        if (data['sourceSwitches'] case final Map switches)
          'sourceSwitches': switches,
        if (data['sourceOrder'] case final List order) 'sourceOrder': order,
        if (data['sourceLayout'] case final Map layout) 'sourceLayout': layout,
        if (data['blurCoversLaunch'] case final String mode)
          'blurCoversLaunch': mode
        else if (data['blurCoversOnLaunch'] case final bool launch)
          'blurCoversLaunch': launch ? 'all' : 'off',
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': profiles.firstWhere((profile) => profile.admin).id,
        if (data['forceLogin'] case final bool force) 'forceLogin': force,
      },
    };
    for (final profile in profiles) {
      final library = libraries[profile.id] as Map;
      contents.addAll({
        _userFile(profile.id, 'history'): library['history'],
        _userFile(profile.id, 'favorites'): library['favorites'],
        _userFile(profile.id, 'followStates'): library['followStates'] ?? {},
        _userFile(profile.id, 'followChecks'): const {},
        // 备份不带 WebDAV 的删除时间戳；恢复后按一份全新的同步基线处理，
        // 避免旧设备的删除标记把刚恢复的记录又从云端删掉。
        _userFile(profile.id, 'syncMeta'): const <String, Object?>{},
        _userFile(profile.id, 'settings'): {
          'source': library['source'],
          'playback': library['playback'] ?? {},
          'downloadPreferences': library['downloadPreferences'] ?? {},
          'recentSearches': library['recentSearches'] ?? [],
          'dramaSkips': _cleanDramaSkips(library['dramaSkips']),
          'dramaSkipDefault': _cleanSkipRange(library['dramaSkipDefault']),
        },
      });
    }
    try {
      await files.replaceAll(contents);
    } catch (_) {
      throw StateError('未能保存，原有记录已保留；请检查存储空间和权限后重试');
    }
    await _removeLegacy();
    if (data['preferences'] case final Map saved) {
      for (final key in _backupPreferences) {
        if (!saved.containsKey(key)) continue;
        final value = saved[key];
        if (key == 'playerVolume') {
          if (value is num) await preferences.setDouble(key, value.toDouble());
        } else if (value is bool) {
          await preferences.setBool(key, value);
        } else if (value is String) {
          await preferences.setString(key, value);
        }
      }
    }
    if (data['music'] case final Map music) {
      await _installMusicBackup(music);
    }
    await _initialize();
    _restoredModules = [
      if (data['modules'] case final List modules) ...modules.cast<String>(),
    ];
    _epoch++;
    _notify();
  }

  Future<void> importBackup(String content) => _queue(() async {
    _requireAdmin();
    await _installBackup(validateBackup(content));
  });

  Future<LocalProfile?> _originalAdmin() async {
    Object? records;
    try {
      final users = await files.read(_usersFile);
      if (users is Map) records = users['profiles'];
    } catch (_) {}
    if (records == null) {
      try {
        final raw = preferences.getString(LocalSnapshot.storageKey);
        final values = raw == null
            ? null
            : (jsonDecode(raw) as Map)['values'] as Map;
        records = jsonDecode(
          (values?['profiles'] as String?) ??
              preferences.getString('profiles') ??
              '[]',
        );
      } catch (_) {}
    }
    for (final row in _list(records)) {
      if (row is Map && row['admin'] == true) {
        try {
          return LocalProfile.fromJson(Map<String, dynamic>.from(row));
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> recoverBackup(String content, {required String pin}) =>
      _queue(() async {
        if (_configurationError == null) throw StateError('请从设置中恢复备份');
        final data = validateBackup(content);
        final originalAdmin = await _originalAdmin();
        final backupAdmin = _readProfiles(
          data['profiles'],
        ).firstWhere((profile) => profile.admin);
        final verifier = originalAdmin?.protected == true
            ? originalAdmin!
            : backupAdmin;
        if (!verifier.protected) throw StateError('无法验证管理员身份，请使用包含管理员密码的备份恢复');
        await _checkPin(verifier, pin);
        await _installBackup(data);
      });

  Future<String> exportRecoveryData() async {
    if (_configurationError == null) throw StateError('请从设置中导出备份');
    return jsonEncode({
      'app': 'zhenguojian',
      'recovery': true,
      'values': {
        for (final key in preferences.getKeys())
          if (LocalSnapshot.legacy(key)) key: preferences.get(key),
      },
      'files': await files.dump(),
    });
  }

  Future<void> reload() => _queue(() async {
    final previousProfiles = _configurationError == null
        ? jsonEncode(_profiles)
        : null;
    final previousId = _current;
    final previousLocked = locked;
    await preferences.reload();
    await _initialize();
    if (_configurationError == null &&
        previousProfiles == jsonEncode(_profiles) &&
        previousId == _current) {
      _locked = previousLocked;
    } else {
      _epoch++;
    }
    _notify();
  });

  Future<void> _queue(Future<void> Function() action) {
    _writes = _writes
        .catchError((Object _) {})
        .then((_) => _erased ? null : action());
    return _writes;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
