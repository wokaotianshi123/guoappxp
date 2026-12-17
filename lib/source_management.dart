import 'models.dart';

/// 分组优化里的一个分组。键是 [SourceLayout] 里持久化的分组标识，
/// 默认取 [SourceSite.classKey]，被用户改到自定义分组后取自定义键。
class ManagedSourceGroup {
  const ManagedSourceGroup(this.key, this.name, this.sources);
  final String key;
  final String name;
  final List<SourceSite> sources;

  bool get isEmpty => sources.isEmpty;
}

/// 站源分组的本机配置：分组改名、分组顺序、站源归属、折叠状态。
///
/// 分组默认值完全来自站源本身（模块清单的类目 / 自定义源、脚本源前缀），
/// 这张表只记录用户手改过的部分——没改过的源永远跟着默认类目走，升级后
/// 新装的源自然落在正确的分组里，不会被旧配置拽到别的组。
class SourceLayout {
  const SourceLayout({
    this.names = const {},
    this.order = const [],
    this.assignments = const {},
    this.collapsed = const {},
  });

  static const empty = SourceLayout();

  /// 自定义分组键 -> 用户改过的显示名。
  final Map<String, String> names;

  /// 分组显示顺序（只记录用户拖动 / 上移下移过的键）。
  final List<String> order;

  /// 站源 id -> 自定义分组键；没有记录的源走 [SourceSite.classKey]。
  final Map<String, String> assignments;

  /// 折叠起来的分组键。
  final Set<String> collapsed;

  static SourceLayout fromJson(Object? value) {
    if (value is! Map) return empty;
    final names = <String, String>{};
    final rawNames = value['names'];
    if (rawNames is Map) {
      for (final entry in rawNames.entries) {
        final key = entry.key;
        final name = entry.value;
        if (key is! String || name is! String) continue;
        final clean = name.trim();
        if (key.isNotEmpty && clean.isNotEmpty) names[key] = clean;
      }
    }
    final assignments = <String, String>{};
    final rawAssignments = value['assignments'];
    if (rawAssignments is Map) {
      for (final entry in rawAssignments.entries) {
        final source = entry.key;
        final group = entry.value;
        if (source is! String || group is! String) continue;
        if (source.isNotEmpty && group.isNotEmpty) assignments[source] = group;
      }
    }
    final order = <String>[];
    final rawOrder = value['order'];
    if (rawOrder is List) {
      for (final key in rawOrder) {
        if (key is! String || key.isEmpty || order.contains(key)) continue;
        order.add(key);
      }
    }
    final collapsed = <String>{};
    final rawCollapsed = value['collapsed'];
    if (rawCollapsed is List) {
      for (final key in rawCollapsed) {
        if (key is String && key.isNotEmpty) collapsed.add(key);
      }
    }
    return SourceLayout(
      names: names,
      order: order,
      assignments: assignments,
      collapsed: collapsed,
    );
  }

  Map<String, Object?> toJson() => {
    if (names.isNotEmpty) 'names': names,
    if (order.isNotEmpty) 'order': order,
    if (assignments.isNotEmpty) 'assignments': assignments,
    if (collapsed.isNotEmpty) 'collapsed': collapsed.toList(),
  };

  /// 站源当前所属分组：用户改过就按配置，否则按站源自身的类目。
  String keyOf(SourceSite site) => assignments[site.id] ?? site.classKey;

  String keyOfId(String id) => assignments[id] ?? SourceSite.byId(id).classKey;

  String nameOf(String key) {
    final custom = names[key];
    if (custom != null && custom.isNotEmpty) return custom;
    return SourceClass.labelOf(key);
  }

  bool isCollapsed(String key) => collapsed.contains(key);

  /// 按配置里的分组顺序排列键；没排过的键按默认类目顺序，最后按名称兜底。
  List<String> arrangeKeys(Iterable<String> keys) {
    final list = keys.toSet().toList()
      ..sort((a, b) {
        final rank = _rank(a).compareTo(_rank(b));
        return rank != 0 ? rank : nameOf(a).compareTo(nameOf(b));
      });
    return list;
  }

  /// 把站源按当前分组归类。默认只返回有源的分组，空分组不占地方；
  /// 传入 [includeEmpty] 时也带上用户显式新建的空分组，供分组管理 /
  /// 修改分组时选择。
  List<ManagedSourceGroup> groups(
    Iterable<SourceSite> sources, {
    bool includeEmpty = false,
  }) {
    final buckets = <String, List<SourceSite>>{};
    for (final source in sources) {
      (buckets[keyOf(source)] ??= []).add(source);
    }
    if (includeEmpty) {
      for (final key in names.keys) {
        buckets.putIfAbsent(key, () => []);
      }
    }
    return [
      for (final key in arrangeKeys(buckets.keys))
        ManagedSourceGroup(key, nameOf(key), buckets[key]!),
    ];
  }

  int _rank(String key) {
    final index = order.indexOf(key);
    return index >= 0 ? index : order.length + SourceClass.rankOf(key);
  }

  SourceLayout withAssignment(String source, String group) => SourceLayout(
    names: names,
    order: order,
    assignments: {...assignments, source: group},
    collapsed: collapsed,
  );

  /// 恢复默认分组：删掉这个源的归属记录。
  SourceLayout withoutAssignment(String source) => SourceLayout(
    names: names,
    order: order,
    assignments: {
      for (final entry in assignments.entries)
        if (entry.key != source) entry.key: entry.value,
    },
    collapsed: collapsed,
  );

  /// 改分组名。传空名表示恢复默认名。
  SourceLayout withName(String group, String name) {
    final clean = name.trim();
    final next = {...names};
    if (clean.isEmpty) {
      next.remove(group);
    } else {
      next[group] = clean;
    }
    return SourceLayout(
      names: next,
      order: order,
      assignments: assignments,
      collapsed: collapsed,
    );
  }

  SourceLayout withGroupOrder(List<String> groups) => SourceLayout(
    names: names,
    order: [
      for (final key in groups)
        if (key.isNotEmpty) key,
    ],
    assignments: assignments,
    collapsed: collapsed,
  );

  SourceLayout withCollapsed(String group, bool value) {
    final next = {...collapsed};
    if (value) {
      next.add(group);
    } else {
      next.remove(group);
    }
    return SourceLayout(
      names: names,
      order: order,
      assignments: assignments,
      collapsed: next,
    );
  }

  /// 删除自定义分组：组内站源回到默认分组，同时清掉改名 / 排序 / 折叠记录。
  SourceLayout withoutGroup(String group) => SourceLayout(
    names: {
      for (final entry in names.entries)
        if (entry.key != group) entry.key: entry.value,
    },
    order: [
      for (final key in order)
        if (key != group) key,
    ],
    assignments: {
      for (final entry in assignments.entries)
        if (entry.value != group) entry.key: entry.value,
    },
    collapsed: {
      for (final key in collapsed)
        if (key != group) key,
    },
  );
}
