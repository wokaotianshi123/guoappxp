import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../background_playback.dart';
import '../core_bridge.dart';
import '../webdav_sync.dart';

enum FormFactor { phone, pad, window, television }

const televisionInset = 58.0;

bool get desktopPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  _ => false,
};

/// 移动端（Android / iOS）：顶栏与底栏不做滚动自动收起。
///
/// 桌面端窗口高、滚动条常驻，收起能多出一行内容；手机上底栏只有 72px，
/// 收起后一往上滑就重新展开，反而把「我的」里的设置项盖住，体验更差。
bool get mobilePlatform => switch (defaultTargetPlatform) {
  TargetPlatform.android || TargetPlatform.iOS => true,
  _ => false,
};

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.repository,
    this.formFactor,
    this.systemColorAvailable = false,
    this.version = '',
    this.backgroundPlayback,
    this.webDavSync,
    this.glassDock = true,
    required super.child,
  });
  final AppRepository repository;
  final FormFactor? formFactor;
  final bool systemColorAvailable;
  final String version;

  /// 底部导航是否启用玻璃底栏。关闭时全局转场与动画也一起减弱。
  final bool glassDock;

  /// 「退出播放页后继续播放」的会话托管者。没装（比如电视端）时为 null。
  final BackgroundPlaybackController? backgroundPlayback;

  /// WebDAV 云同步控制器。没配置时为 null。
  final WebDavSyncController? webDavSync;

  bool get television => formFactor == FormFactor.television;

  static AppScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!;

  static FormFactor formFactorOf(BuildContext context) {
    if (of(context).formFactor case final form?) return form;
    final size = MediaQuery.sizeOf(context);
    if (desktopPlatform) {
      return size.width >= 600 ? FormFactor.window : FormFactor.phone;
    }
    return size.shortestSide >= 600 ? FormFactor.pad : FormFactor.phone;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      repository != oldWidget.repository ||
      formFactor != oldWidget.formFactor ||
      systemColorAvailable != oldWidget.systemColorAvailable ||
      version != oldWidget.version ||
      glassDock != oldWidget.glassDock ||
      webDavSync != oldWidget.webDavSync ||
      backgroundPlayback != oldWidget.backgroundPlayback;
}
