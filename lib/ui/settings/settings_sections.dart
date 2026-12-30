import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_build.dart';
import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_skip.dart' show skipPresetSeconds;
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../window_on_top.dart';
import '../app_scope.dart';
import '../player/danmaku_settings.dart';
import '../player/direct_play_page.dart';
import '../player/playback_speed_slider.dart';
import '../users/users_view.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'appearance_settings.dart';
import 'backup_actions.dart';
import 'boss_key_tile.dart';
import 'diary_view.dart';
import 'settings_rows.dart';
import 'skip_default_settings.dart';
import 'storage_view.dart';
import 'update_tile.dart';
import 'webdav_card.dart';

enum SettingsGroup {
  appearance('外观', Icons.palette_outlined),
  playback('播放', Icons.play_arrow_rounded),
  danmaku('弹幕', Icons.subtitles_outlined),
  download('下载', Icons.download_rounded),
  storage('存储', Icons.folder_outlined),
  proxy('代理', Icons.language_rounded),
  users('用户', Icons.manage_accounts_outlined),
  about('关于', Icons.info_outline_rounded),
  diagnostics('诊断', Icons.receipt_long_outlined);

  const SettingsGroup(this.label, this.icon);
  final String label;
  final IconData icon;
}

typedef OpenSubpage = void Function(String title, WidgetBuilder body);

const adminOnly = '需要管理员';
const _noDownload = '当前用户没有下载权限';
const _proxyModes = {'auto': '自动', 'direct': '直连', 'manual': '手动代理'};
const _sourceProxyModes = {'follow': '跟随全局', ..._proxyModes};
const _counts = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6'};
const _decoders = {
  TelevisionDecoder.optimized: '默认',
  TelevisionDecoder.hardware: '硬解（兼容）',
  TelevisionDecoder.software: '软解（兼容）',
  TelevisionDecoder.hardwareDirect: '硬解（直通）',
};
Map<int, String> _skipOptions(int current) => {
  for (final seconds in {...skipPresetSeconds, current}.toList()..sort())
    seconds: seconds == 0 ? '关闭' : '$seconds 秒',
};
// 「硬解（修正偏蓝）」已移除：它在多数设备上并不生效，还容易导致黑屏（#144、#240、#244）。
const _links = [
  [
    ('GitHub · 重建版', String.fromEnvironment('PROJECT_URL')),
    ('GitHub · 原作者', 'https://github.com/fish2018'),
  ],
  [
    ('Telegram · 交流群组', String.fromEnvironment('TELEGRAM_GROUP_URL')),
    ('Telegram · 更新频道', String.fromEnvironment('TELEGRAM_CHANNEL_URL')),
  ],
];

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.group,
    required this.store,
    required this.editor,
    required this.open,
  });
  final SettingsGroup group;
  final LocalStore store;
  final ResourceSettingsEditor editor;
  final OpenSubpage open;

  Future<void> _saveResource(BuildContext context, ResourceSettings settings) =>
      saveSetting(context, () => editor.save(settings));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, editor]),
    builder: (context, _) => group == SettingsGroup.appearance
        ? AppearanceSettings(store: store)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: switch (group) {
              SettingsGroup.playback => _playback(context),
              SettingsGroup.danmaku => _danmaku(context),
              SettingsGroup.download => _download(context),
              SettingsGroup.storage => _storage(),
              SettingsGroup.proxy => _proxy(context),
              SettingsGroup.users => [UsersView(store: store, open: open)],
              SettingsGroup.about => _about(context),
              SettingsGroup.diagnostics => _diagnostics(),
              _ => const [],
            },
          ),
  );

  Widget? _editorError() => switch (editor.error) {
    final error? => SettingsTile(
      title: '无法读取网络与下载设置',
      subtitle: error,
      trailing: const Icon(Icons.refresh_rounded),
      onTap: editor.load,
    ),
    null => null,
  };

  List<Widget> _danmaku(BuildContext context) {
    final preferences = store.playbackPreferences;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          SwitchTile(
            title: '显示弹幕',
            subtitle: '与播放页的弹幕开关同步',
            value: preferences.danmaku,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmaku: value)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: DanmakuSettings(
              preferences: preferences,
              save: savePreferences,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _playback(BuildContext context) {
    final preferences = store.playbackPreferences;
    final television = AppScope.of(context).television;
    // updater 形式：队列内读当前值 copyWith，连拨开关不互相冲掉。
    Future<void> savePreferences(
      PlaybackPreferences Function(PlaybackPreferences current) update,
    ) => saveSetting(context, () => store.updatePlaybackPreferences(update));
    return [
      SettingsCard(
        children: [
          // 自定义倍速 0.25~4.0、0.01 微调：电视端用离散档，其余端用滑块。
          if (television)
            ValueTile<double>(
              title: '默认倍速',
              subtitle: '与播放器内设置同步',
              options: {for (final speed in playbackSpeeds) speed: speedLabel(speed)},
              value: preferences.speed,
              onChanged: (speed) =>
                  savePreferences((p) => p.copyWith(speed: speed)),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: PlaybackSpeedSlider(
                title: '默认倍速',
                speed: preferences.speed,
                onCommit: (speed) => savePreferences(
                  (p) => p.copyWith(speed: clampCustomSpeed(speed)),
                ),
              ),
            ),
          ValueTile<double>(
            title: '长按倍速',
            subtitle: '按住画面或方向键时临时使用的倍速',
            options: {for (final speed in boostSpeeds) speed: '${speed}x'},
            value: preferences.boostSpeed,
            onChanged: (speed) =>
                savePreferences((p) => p.copyWith(boostSpeed: speed)),
          ),
          ValueTile<int>(
            title: '默认清晰度',
            subtitle: '指定清晰度不可用时，使用源站可用画质',
            options: {
              for (final quality in {
                ...DownloadPreferences.qualities,
                preferences.quality,
              }.toList()..sort((a, b) => b - a))
                quality: quality == 0 ? '自动（优先高清）' : '${quality}P',
            },
            value: preferences.quality,
            onChanged: (quality) =>
                savePreferences((p) => p.copyWith(quality: quality)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: SkipDefaultSettings(
              range: store.dramaSkipDefault,
              onCommit: (range) =>
                  saveSetting(context, () => store.setDramaSkipDefault(range)),
            ),
          ),
        ],
      ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '60帧补帧',
            subtitle: '把低帧率视频插值平滑到60帧，动作更流畅；mpv内核生效，耗电增加，下次打开视频时生效',
            value: preferences.effectiveFrameInterpolation,
            onChanged: (value) => savePreferences(
              (p) => p.copyWith(
                frameInterpolation: value,
                frameInterpolation60: value,
              ),
            ),
          ),
          SwitchTile(
            title: '画质增强',
            subtitle: '高质量缩放、锐化与去色带，低清源更清晰；mpv内核生效',
            value: preferences.qualityEnhance,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(qualityEnhance: value)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          ValueTile<PlaybackFailureMode>(
            title: '播放失败时',
            subtitle: '自动先换本剧其他线路，仍失败再换其他站点的同名剧同集续播；也可只换线、只换站或关闭',
            options: {
              for (final mode in PlaybackFailureMode.values) mode: mode.label,
            },
            value: preferences.failureMode,
            onChanged: (mode) =>
                savePreferences((p) => p.copyWith(failureMode: mode)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '音量增强',
            subtitle: '音量可调到 200%（约 +6dB），适合片源声音偏小的视频；过大可能破音',
            value: preferences.volumeBoost,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(volumeBoost: value)),
          ),
          ValueTile<int>(
            title: '片头跳过',
            subtitle: '全局默认；播放页里可按剧单独调整并记忆',
            options: _skipOptions(preferences.skipIntroSeconds),
            value: preferences.skipIntroSeconds,
            onChanged: (seconds) =>
                savePreferences((p) => p.copyWith(skipIntroSeconds: seconds)),
          ),
          ValueTile<int>(
            title: '片尾跳过',
            subtitle: '剩余时长到设定秒数时自动下一集，无下一集则结束',
            options: _skipOptions(preferences.skipOutroSeconds),
            value: preferences.skipOutroSeconds,
            onChanged: (seconds) =>
                savePreferences((p) => p.copyWith(skipOutroSeconds: seconds)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          SettingsTile(
            title: '本地 / 网址播放',
            subtitle: '播放本地文件或输入 m3u8、mp4 等网址直链',
            icon: Icons.folder_open_rounded,
            onTap: () => open('本地 / 网址播放', (_) => DirectPlayView(store: store)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          ValueTile<TelevisionDecoder>(
            title: '解码方式',
            subtitle: '有声音没画面或卡顿时可换兼容方式，下次打开视频时生效',
            options: _decoders,
            value: preferences.televisionDecoder,
            onChanged: (decoder) => savePreferences(
              (p) => p.copyWith(televisionDecoder: decoder),
            ),
          ),
          ValueTile<PlaybackEngine>(
            title: '播放管线',
            subtitle: '兼容管线沿用 iDuanJu 的恢复次序，反复取流失败时更稳；原生为原来的流程',
            options: {
              for (final engine in PlaybackEngine.values) engine: engine.label,
            },
            value: preferences.playbackEngine,
            onChanged: (engine) =>
                savePreferences((p) => p.copyWith(playbackEngine: engine)),
          ),
          SwitchTile(
            title: '过滤 HLS 插播广告',
            subtitle: '播放和下载时跳过 m3u8 中的插播广告切片；如个别视频缺段可关闭，下次打开或新建下载时生效',
            value: preferences.adBlock,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(adBlock: value)),
          ),
          if (Platform.isAndroid) const _RenderingTile(),
          SwitchTile(
            title: '自动播放下一集',
            subtitle: '本集播完后自动连播下一集',
            value: preferences.autoAdvance,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(autoAdvance: value)),
          ),
          SwitchTile(
            title: '看完自动推荐',
            subtitle: preferences.autoAdvance
                ? '整部或整季看完后直接接着播同类同风格的剧，无限连播；关闭后看完就停'
                : '需同时开启自动播放下一集；关闭后看完就停，不自动推荐',
            value: preferences.autoAdvance && preferences.reserveRecommend,
            onChanged: preferences.autoAdvance
                ? (value) => savePreferences(
                    (p) => p.copyWith(reserveRecommend: value),
                  )
                : null,
          ),
          SwitchTile(
            title: '预加载接下来 5 集',
            subtitle: '开播后滚动准备接下来 5 集，弱网自动只保近端',
            value: preferences.preload,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(preload: value)),
          ),
          SwitchTile(
            title: '预开下一集',
            subtitle: preferences.preload
                ? '提前就绪下一集，切集更快'
                : '需先开启预加载接下来 5 集',
            value:
                preferences.preload &&
                preferences.preopens(television: television),
            onChanged: preferences.preload
                ? (value) =>
                      savePreferences((p) => p.copyWith(preopen: value))
                : null,
          ),
        ],
      ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '双击快退/快进',
              subtitle: '左侧双击快退，右侧双击快进，关闭时均为暂停',
              value: preferences.doubleTapSeek,
              onChanged: (value) =>
                  savePreferences((p) => p.copyWith(doubleTapSeek: value)),
            ),
            SwitchTile(
              title: '滑动调节亮度/音量',
              subtitle: '横屏全屏时左侧上下滑动调整亮度，右侧上下滑动调整音量',
              value: preferences.swipeLevels,
              onChanged: (value) =>
                  savePreferences((p) => p.copyWith(swipeLevels: value)),
            ),
            SwitchTile(
              title: '上下滑动切换剧集',
              subtitle: preferences.swipeLevels
                  ? '需先关闭滑动调节亮度/音量'
                  : '横屏全屏时上滑播放下一集，下滑播放上一集；滑够距离松手才切换，防误触',
              value: preferences.swipeEpisodes,
              onChanged: preferences.swipeLevels
                  ? null
                  : (value) => savePreferences(
                      (p) => p.copyWith(swipeEpisodes: value),
                    ),
            ),
            SwitchTile(
              title: '竖屏自动隐藏播控',
              subtitle: '竖屏播放几秒后隐藏标题、进度条和选集，单击画面重新显示（不暂停）',
              value: preferences.autoHideControls,
              onChanged: (value) => savePreferences(
                (p) => p.copyWith(autoHideControls: value),
              ),
            ),
            SwitchTile(
              title: '状态栏跟随播控隐藏',
              subtitle: preferences.autoHideControls
                  ? '播控隐藏时一起收起系统状态栏和导航栏'
                  : '需先打开竖屏自动隐藏播控',
              value:
                  preferences.autoHideControls && preferences.hideSystemBars,
              onChanged: preferences.autoHideControls
                  ? (value) => savePreferences(
                      (p) => p.copyWith(hideSystemBars: value),
                    )
                  : null,
            ),
            SwitchTile(
              title: '横屏视频也使用竖屏样式',
              subtitle: '竖屏观看横屏视频时画面居中，上下滑动切集，点选集右边的按钮进入全屏',
              value: preferences.portraitStyleForWide,
              onChanged: (value) => savePreferences(
                (p) => p.copyWith(portraitStyleForWide: value),
              ),
            ),
            if (!television)
              SwitchTile(
                title: '点开剧集直接播放（不进入详情页）',
                subtitle: '跳过详情页直接进入播放，返回时回到列表',
                value: preferences.directPlay,
                onChanged: (value) =>
                    savePreferences((p) => p.copyWith(directPlay: value)),
              ),
            SwitchTile(
              title: '横屏底部进度线',
              subtitle: '横屏全屏播控隐藏后，在画面底边保留一条细进度线',
              value: preferences.progressLine,
              onChanged: (value) =>
                  savePreferences((p) => p.copyWith(progressLine: value)),
            ),
          ],
        ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '全屏显示时间',
            subtitle: '全屏播放时在画面顶部显示当前时间',
            value: preferences.showClock,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(showClock: value)),
          ),
          SwitchTile(
            title: '全屏显示网速',
            subtitle: '全屏播放时在画面顶部显示当前下载速度',
            value: preferences.showNetworkSpeed,
            onChanged: (value) =>
                savePreferences((p) => p.copyWith(showNetworkSpeed: value)),
          ),
        ],
      ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '离开应用时自动小窗',
              subtitle: '播放中回到桌面时自动进入画中画',
              value: preferences.autoPictureInPicture,
              onChanged: (value) => savePreferences(
                (p) => p.copyWith(autoPictureInPicture: value),
              ),
            ),
          ],
        ),
      if (MediaControls.backgroundToggleSupported || !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '听书模式',
              subtitle: television
                  ? '开：切到后台后继续播放；关：切后台暂停'
                  : Platform.isAndroid || Platform.isIOS
                  ? '开：返回详情页、切后台或锁屏后继续播放，底部小条可控制；关：返回即停止播放'
                  : '开：返回详情页或最小化后继续播放，底部小条可控制；关：返回即停止播放',
              value: preferences.listenMode,
              onChanged: (value) => savePreferences(
                (p) => p.copyWith(
                  listenMode: value,
                  backgroundPlayback: value,
                  keepPlayingOnExit: value,
                ),
              ),
            ),
          ],
        ),
      if (Platform.isWindows || Platform.isMacOS)
        SettingsCard(
          children: [
            ValueListenableBuilder(
              valueListenable: windowOnTop,
              builder: (context, enabled, _) => SwitchTile(
                title: '窗口置顶',
                subtitle: '窗口始终显示在其他窗口上方，重启应用后仍然生效',
                value: enabled,
                onChanged: (value) =>
                    saveSetting(context, () => setWindowOnTop(value)),
              ),
            ),
            const BossKeyTile(),
          ],
        ),
    ];
  }

  List<Widget> _download(BuildContext context) {
    final canDownload = store.canDownload;
    final admin = store.profile.admin;
    final preferences = store.downloadPreferences;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    void savePreferences(DownloadPreferences next) =>
        saveSetting(context, () => store.setDownloadPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<int>(
            title: '默认画质',
            subtitle: canDownload ? '指定画质不可用时，使用源站可用画质' : _noDownload,
            options: {
              for (final quality in DownloadPreferences.qualities)
                quality: quality == 0 ? '自动（优先高清）' : '${quality}P',
            },
            value: preferences.quality,
            onChanged: canDownload
                ? (quality) =>
                      savePreferences(preferences.copyWith(quality: quality))
                : null,
          ),
          SwitchTile(
            title: '默认包含 VIP 集',
            subtitle: canDownload ? 'VIP 集可能仅提供试看内容，下载前仍可调整选择' : _noDownload,
            value: preferences.includeVip,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(includeVip: value))
                : null,
          ),
        ],
      ),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<int>(
            title: '同时下载数量',
            subtitle: admin ? null : adminOnly,
            options: _counts,
            value: settings?.downloadConcurrency,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadConcurrency: value),
                  )
                : null,
          ),
          SwitchTile(
            title: '按站源分类保存',
            subtitle: admin ? '新任务放入各站源的子目录，已有下载继续使用原位置' : adminOnly,
            value: settings?.downloadBySource ?? false,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadBySource: value),
                  )
                : null,
          ),
        ],
      ),
      if (Platform.isAndroid)
        SettingsCard(
          children: [
            SwitchTile(
              title: '下载完成后自动导出',
              subtitle: canDownload
                  ? '导出到 Movies/剧名/，相册和文件管理器可见，卸载后保留'
                  : _noDownload,
              value: store.autoExport,
              onChanged: canDownload
                  ? (value) => _setAutoExport(context, value)
                  : null,
            ),
            SwitchTile(
              title: '自动导出后删除 App 内副本',
              subtitle: canDownload ? '删除后 App 内不能再离线播放' : _noDownload,
              value: store.deleteAfterAutoExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterAutoExport(value),
                    )
                  : null,
            ),
            SwitchTile(
              title: '手动导出后删除 App 内副本',
              subtitle: canDownload ? '在已下载剧页「编辑」里点「导出」后删除' : _noDownload,
              value: store.deleteAfterManualExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterManualExport(value),
                    )
                  : null,
            ),
          ],
        ),
      if (Platform.isIOS) const _Note('iOS 下载和媒体处理需要保持应用在前台；切到后台会暂停，回到前台后可继续。'),
    ];
  }

  Future<void> _setAutoExport(BuildContext context, bool value) =>
      saveSetting(context, () async {
        if (value && !await AppDevice.requestVideoExport()) {
          throw AppFailure('未获得存储权限，无法自动导出');
        }
        await store.setAutoExport(value);
      });

  List<Widget> _storage() => [
    if (!store.canDownload) const _Note(_noDownload),
    WebDavCard(store: store),
    StorageView(store: store),
    // 备份跟下载目录/数据清理同属「这台机器上的数据」，放一起更好找。
    _BackupCard(store: store),
  ];

  List<Widget> _proxy(BuildContext context) {
    final admin = store.profile.admin;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    final mode = settings?.proxyMode;
    return [
      if (settings != null && settings.warning.isNotEmpty)
        _Note(settings.warning),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<String>(
            title: '连接方式',
            subtitle: !admin
                ? adminOnly
                : switch (mode) {
                    'auto' when settings!.systemProxyStatus.isNotEmpty =>
                      settings.systemProxyStatus,
                    'auto' => '使用系统静态代理；未配置时使用环境变量或直连',
                    _ => null,
                  },
            options: _proxyModes,
            value: mode,
            onChanged: editable
                ? (value) => value == 'manual'
                      ? _editProxy(context, settings)
                      : _saveResource(
                          context,
                          settings.copyWith(proxyMode: value),
                        )
                : null,
          ),
          if (mode == 'manual')
            SettingsTile(
              title: '代理地址',
              subtitle: '支持 HTTP、HTTPS、SOCKS5；仅保存在本机，不进入配置备份',
              value: settings!.proxyUrl.isEmpty ? '未设置' : '已设置',
              enabled: editable,
              onTap: () => _editProxy(context, settings),
            ),
        ],
      ),
      if (settings != null) ..._sourceProxies(context, settings, editable),
    ];
  }

  List<Widget> _sourceProxies(
    BuildContext context,
    ResourceSettings settings,
    bool editable,
  ) {
    // 内核只注册了内置 / 模块源；XBPQ、JS、PY 沙箱源由 LocalStore 单独装着。
    // 两处合起来才是用户能看到的全部站源，代理设置都要列出来。
    final groups = <String, String>{};
    for (final site in [...SourceSite.allValues, ...store.permittedSources]) {
      if (site.id.isEmpty) continue;
      groups.putIfAbsent(site.groupId, () => site.groupName);
    }
    if (groups.isEmpty) return const [];
    return [
      const _Note('站源单独设置后，该站源的请求、播放与下载优先使用这里的方式'),
      SettingsCard(
        children: [
          for (final MapEntry(key: group, value: name) in groups.entries) ...[
            ValueTile<String>(
              title: name,
              options: _sourceProxyModes,
              value: settings.sourceProxies[group]?.mode ?? 'follow',
              onChanged: editable
                  ? (value) => switch (value) {
                      'manual' => _editSourceProxy(context, settings, group),
                      'follow' => _saveResource(
                        context,
                        settings.withSourceProxy(group, null),
                      ),
                      _ => _saveResource(
                        context,
                        settings.withSourceProxy(group, SourceProxy(value)),
                      ),
                    }
                  : null,
            ),
            if (settings.sourceProxies[group]?.mode == 'manual')
              SettingsTile(
                title: '$name · 代理地址',
                value: '已设置',
                enabled: editable,
                onTap: () => _editSourceProxy(context, settings, group),
              ),
          ],
        ],
      ),
    ];
  }

  Future<void> _editSourceProxy(
    BuildContext context,
    ResourceSettings settings,
    String group,
  ) async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) =>
          _ProxyDialog(initial: settings.sourceProxies[group]?.url ?? ''),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.withSourceProxy(group, SourceProxy('manual', address)),
    );
  }

  Future<void> _editProxy(
    BuildContext context,
    ResourceSettings settings,
  ) async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => _ProxyDialog(initial: settings.proxyUrl),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.copyWith(proxyMode: 'manual', proxyUrl: address),
    );
  }

  List<Widget> _about(BuildContext context) {
    final version = AppScope.of(context).version;
    return [
      SettingsCard(
        children: [
          SettingsTile(
            title: appName,
            value: version.isEmpty ? '版本未知' : '版本 $version',
          ),
          UpdateCheckTile(currentVersion: version),
          SwitchTile(
            title: '红果模块自动更新',
            subtitle: '启动时和每 6 小时检查内置红果站源新版，静默热更新，失败保留旧版',
            value: store.hongguoAutoUpdate,
            onChanged: (value) =>
                saveSetting(context, () => store.setHongguoAutoUpdate(value)),
          ),
          const _HongguoUpdateTile(),
        ],
      ),
      for (final links in _links)
        if (links.any((link) => link.$2.isNotEmpty))
          SettingsCard(
            children: [
              for (final (title, url) in links)
                if (url.isNotEmpty)
                  SettingsTile(
                    title: title,
                    subtitle: url.replaceFirst('https://', ''),
                    onTap: () => _openLink(context, url),
                  ),
            ],
          ),
    ];
  }

  Future<void> _openLink(BuildContext context, String url) async {
    final opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (opened) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法打开浏览器，链接已复制')));
    }
  }

  List<Widget> _diagnostics() => [
    SettingsCard(
      children: [
        SettingsTile(
          title: '播放调试日记',
          subtitle: '查看并复制应用运行与播放器的详细事件日志',
          onTap: () => open('播放调试日记', (_) => const DiaryView()),
        ),
      ],
    ),
  ];
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.store});
  final LocalStore store;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    return SettingsCard(
      children: [
        SettingsTile(
          title: '导出备份',
          subtitle: admin
              ? '包含本地用户、追剧、观看记录、设置、站源分组、模块、JS / PY 脚本源、自定义XBPQ，以及听歌音源、歌单和最近播放；不含视频文件'
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => exportBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: '恢复备份',
          subtitle: admin
              ? '替换本机的用户、追剧、观看记录、设置、站源分组、脚本源、自定义XBPQ 与听歌数据，并重新安装备份里的模块；已下载视频保留'
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => restoreBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: '导出到 WebDAV',
          subtitle: admin
              ? '将全量备份（用户、追剧、观看记录、设置、模块与脚本源等）上传到 WebDAV'
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => exportBackupWebDav(context, widget.store)),
        ),
        SettingsTile(
          title: '从 WebDAV 恢复',
          subtitle: admin
              ? '读取 WebDAV 上的全量备份并恢复全部内容，已下载视频保留'
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => restoreBackupWebDav(context, widget.store)),
        ),
      ],
    );
  }
}

class _RenderingTile extends StatefulWidget {
  const _RenderingTile();

  @override
  State<_RenderingTile> createState() => _RenderingTileState();
}

class _RenderingTileState extends State<_RenderingTile> {
  bool? _compatible;

  @override
  void initState() {
    super.initState();
    AppDevice.compatibleRendering().then((value) {
      if (mounted) setState(() => _compatible = value);
    });
  }

  Future<void> _switch(bool enabled) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(enabled ? '开启兼容渲染模式？' : '关闭兼容渲染模式？'),
        content: const Text('需要重启应用才能生效，正在进行的下载会中断。'),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('立即重启'),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (!await AppDevice.setCompatibleRendering(enabled) && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('兼容渲染模式未能保存，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) => SwitchTile(
    title: '兼容渲染模式',
    subtitle: '改用 Skia 渲染（关闭 Impeller），用于换了解码方式仍没有画面的设备',
    value: _compatible ?? false,
    onChanged: _compatible == null ? null : _switch,
  );
}

class _HongguoUpdateTile extends StatefulWidget {
  const _HongguoUpdateTile();

  @override
  State<_HongguoUpdateTile> createState() => _HongguoUpdateTileState();
}

class _HongguoUpdateTileState extends State<_HongguoUpdateTile> {
  var _busy = false;

  Future<void> _check() async {
    setState(() => _busy = true);
    String message;
    try {
      final version = await AppScope.of(context).repository
          .updateBundledModules();
      message = version.isEmpty ? '红果模块已是最新，或检查失败已保留当前版本' : '红果模块已更新到 $version';
    } catch (failure) {
      message = '红果模块检查失败：$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: '检查红果模块更新',
    value: _busy ? '检查中' : null,
    onTap: _busy ? null : _check,
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog({required this.initial});
  final String initial;

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late final _address = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    final address = _address.text.trim();
    if (address.isNotEmpty) Navigator.pop(context, address);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('代理地址'),
    content: SizedBox(
      width: 420,
      child: FormTextField(
        controller: _address,
        autofocus: true,
        url: true,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          hintText: 'http://127.0.0.1:7890',
          helperText: '支持 HTTP、HTTPS、SOCKS5',
        ),
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: const Text('保存')),
      ),
    ],
  );
}
