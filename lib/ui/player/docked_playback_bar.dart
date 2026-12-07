import 'package:flutter/material.dart';

import '../../background_playback.dart';
import '../../local_store.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../widgets/cover_image.dart';
import 'playback_page.dart';
import 'player_surface.dart';

/// 播放中返回主界面后，屏幕底部那条迷你控制条。
///
/// 只在「退出播放页后继续播放」接管成功（[BackgroundPlaybackController.active]）
/// 时出现；点整条回到播放页，右侧三个按钮分别是播放/暂停、下一集、关闭。
class DockedPlaybackBar extends StatelessWidget {
  const DockedPlaybackBar({
    super.key,
    required this.store,
    this.bottomInset = false,
  });

  final LocalStore store;

  /// 底部是否被导航栏之类的东西压着——真的时候多留一点安全区。
  final bool bottomInset;

  void _restore(BuildContext context, BackgroundPlaybackController background) {
    final handle = background.take();
    if (handle == null) return;
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => PlaybackPage(store: store, handle: handle),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 电视端没有「主界面」这一层，永远不显示。
    if (AppScope.formFactorOf(context) == FormFactor.television) {
      return const SizedBox.shrink();
    }
    final background = AppScope.of(context).backgroundPlayback;
    if (background == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: background,
      builder: (context, _) {
        final session = background.session;
        if (session == null || !session.usable) {
          return const SizedBox.shrink();
        }
        return _BarContent(
          session: session,
          bottomInset: bottomInset,
          onRestore: () => _restore(context, background),
          onClose: background.stop,
        );
      },
    );
  }
}

class _BarContent extends StatelessWidget {
  const _BarContent({
    required this.session,
    required this.bottomInset,
    required this.onRestore,
    required this.onClose,
  });

  final PlaybackSession session;
  final bool bottomInset;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  String _subtitle() {
    final label = session.episode.title;
    if (session.error != null) return '播放失败';
    if (session.loading) return '正在加载 · $label';
    if (!session.playing) return '已暂停 · $label';
    return label;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        bottom: bottomInset,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ProgressStripe(player: session.player),
            InkWell(
              onTap: onRestore,
              child: SizedBox(
                height: 60,
                child: Row(
                  children: [
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 34,
                      height: 46,
                      child: DramaCover(
                        drama: session.detail.drama,
                        radius: 6,
                        details: false,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.detail.drama.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _subtitle(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _PlayButton(session: session),
                    if (session.hasNext)
                      IconButton(
                        icon: const Icon(Icons.skip_next_rounded),
                        tooltip: '下一集',
                        onPressed: () => session.next(),
                      ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: '停止播放',
                      onPressed: onClose,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.session});

  final PlaybackSession session;

  @override
  Widget build(BuildContext context) {
    if (session.error != null) {
      return IconButton(
        icon: const Icon(Icons.refresh_rounded),
        tooltip: '重试',
        onPressed: () => session.retry(),
      );
    }
    return StreamBuilder<bool>(
      stream: session.player.stream.playing,
      initialData: session.player.state.playing,
      builder: (context, snapshot) {
        final playing = snapshot.data ?? false;
        return IconButton(
          icon: Icon(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          ),
          tooltip: playing ? '暂停' : '播放',
          onPressed: session.togglePlayback,
        );
      },
    );
  }
}

class _ProgressStripe extends StatelessWidget {
  const _ProgressStripe({required this.player});

  final dynamic player;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: PlaybackProgressBuilder(
        player: player,
        builder: (context) {
          final state = player.state;
          final total = state.duration.inMilliseconds;
          final value = total <= 0
              ? 0.0
              : (state.position.inMilliseconds / total).clamp(0.0, 1.0);
          return SizedBox(
            height: 2,
            child: LinearProgressIndicator(value: value.toDouble()),
          );
        },
      ),
    );
  }
}
