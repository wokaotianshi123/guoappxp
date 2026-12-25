import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../widgets/cover_image.dart';
import '../widgets/motion/motion_widgets.dart';
import 'detail_page.dart';

/// 演员主页：头像 / 简介 / 合作演员 / 参演作品。
///
/// 演员数据来自脚本源的 `person(id)`；作品就是普通的 [Drama]，点开后
/// 直接复用详情页，不另造一套播放链路。
class ActorPage extends StatefulWidget {
  const ActorPage({
    super.key,
    required this.store,
    required this.actor,
  });
  final LocalStore store;
  final ActorInfo actor;

  @override
  State<ActorPage> createState() => _ActorPageState();
}

class _ActorPageState extends State<ActorPage> {
  ActorProfile? _profile;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await AppScope.of(context).repository.person(
        widget.actor.source,
        widget.actor.id,
      );
      if (!mounted) return;
      setState(() => _profile = profile);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _openActor(ActorInfo actor) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ActorPage(store: widget.store, actor: actor),
      ),
    );
  }

  void _openWork(Drama drama) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(store: widget.store, drama: drama),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final profile = _profile;
    final headerActor = _headerActor(profile);
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: _header(context, headerActor, colors),
      ),
    ];
    if (profile == null) {
      slivers.add(
        _loading
            ? const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
              )
            : SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.person_off_outlined,
                            size: 44, color: colors.onSurfaceVariant),
                        const SizedBox(height: 12),
                        Text(
                          _error ?? '暂时没有演员信息',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _load,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      );
    } else {
      if (profile.related.isNotEmpty) {
        slivers.add(
          SliverToBoxAdapter(
            child: _related(context, profile.related, colors),
          ),
        );
      }
      slivers.add(
        SliverLayoutBuilder(
          builder: (context, constraints) {
            const horizontalPadding = 32.0;
            final width = math.max(
              120.0,
              constraints.crossAxisExtent - horizontalPadding,
            );
            final (columns, spacing, runSpacing) = _workGridLayout(
              context,
              width,
            );
            final tileWidth = (width - (columns - 1) * spacing) / columns;
            final scaler = MediaQuery.textScalerOf(context);
            final captionHeight =
                6 + scaler.scale(12) * 1.3 * 2 + scaler.scale(11) * 1.3;
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _work(profile.works[index], colors),
                  childCount: profile.works.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: runSpacing,
                  mainAxisExtent: tileWidth * 1.5 + captionHeight,
                ),
              ),
            );
          },
        ),
      );
      if (profile.works.isEmpty) {
        slivers.add(
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: Text('暂无参演作品')),
            ),
          ),
        );
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(headerActor.name.isEmpty ? '演员' : headerActor.name),
      ),
      body: CustomScrollView(slivers: slivers),
    );
  }

  ActorInfo _headerActor(ActorProfile? profile) {
    final base = widget.actor;
    final person = profile?.person;
    if (person == null) return base;
    return ActorInfo(
      id: person.id.isNotEmpty ? person.id : base.id,
      name: person.name.isNotEmpty ? person.name : base.name,
      avatar: person.avatar.isNotEmpty ? person.avatar : base.avatar,
      role: person.role.isNotEmpty ? person.role : base.role,
      intro: person.intro.isNotEmpty ? person.intro : base.intro,
      source: person.source.isNotEmpty ? person.source : base.source,
    );
  }

  Widget _header(
    BuildContext context,
    ActorInfo actor,
    ColorScheme colors,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _avatar(context, actor, 56),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  actor.name,
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w700),
                ),
                if (actor.role.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      actor.role,
                      style: TextStyle(color: colors.primary),
                    ),
                  ),
                if (actor.intro.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      actor.intro,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13, color: colors.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _related(
    BuildContext context,
    List<ActorInfo> related,
    ColorScheme colors,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 10),
          child: Text(
            '合作演员',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: colors.onSurface,
            ),
          ),
        ),
        SizedBox(
          height: 92,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            scrollDirection: Axis.horizontal,
            itemCount: related.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, index) {
              final actor = related[index];
              return SizedBox(
                width: 56,
                child: GestureDetector(
                  onTap: () => _openActor(actor),
                  child: Column(
                    children: [
                      _avatar(context, actor, 52),
                      const SizedBox(height: 6),
                      Text(
                        actor.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 参演作品与发现页海报保持接近的卡片宽度，宽屏按可用宽度增加列数，
  /// 避免固定 3 列时每张卡片被拉得过大。
  (int, double, double) _workGridLayout(BuildContext context, double width) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => (3, 10.0, 18.0),
        FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 20.0),
        FormFactor.window => (
          math.max(2, ((width + 18) / 178).floor()).clamp(2, 8),
          18.0,
          20.0,
        ),
        FormFactor.television => (
          ((width + 20) / 120).floor().clamp(3, 8),
          20.0,
          24.0,
        ),
      };

  Widget _work(Drama drama, ColorScheme colors) {
    return GestureDetector(
      onTap: () => _openWork(drama),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(aspectRatio: 2 / 3, child: DramaCover(drama: drama)),
          const SizedBox(height: 6),
          Text(
            drama.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
          if (drama.episodes > 0)
            Text(
              '全${drama.episodes}集',
              style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  Widget _avatar(BuildContext context, ActorInfo actor, double size) {
    final url = actor.avatar;
    final decode = (size * MediaQuery.of(context).devicePixelRatio).round();
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url.startsWith('http')
            ? Stack(
                fit: StackFit.expand,
                children: [
                  _placeholder(actor),
                  Image.network(
                    url,
                    fit: BoxFit.cover,
                    cacheWidth: decode,
                    cacheHeight: decode,
                    filterQuality: FilterQuality.low,
                    frameBuilder: fadeInFrameBuilder,
                    errorBuilder: (_, _, _) => _placeholder(actor),
                  ),
                ],
              )
            : _placeholder(actor),
      ),
    );
  }

  Widget _placeholder(ActorInfo actor) {
    return Container(
      color: Colors.grey.shade300,
      alignment: Alignment.center,
      child: Text(
        actor.name.isEmpty ? '演' : actor.name.substring(0, 1),
        style: const TextStyle(
            fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
      ),
    );
  }
}
