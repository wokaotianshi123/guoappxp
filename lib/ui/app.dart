import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../app_build.dart';
import '../app_device.dart';
import '../background_playback.dart';
import '../core_bridge.dart';
import '../local_store.dart';
import '../theme_color.dart';
import '../web_verify.dart';
import 'app_scope.dart';
import 'cover_blur.dart';
import 'device_registration.dart';
import 'shell/app_shell.dart';
import 'theme/app_theme.dart';
import 'theme/motion.dart';
import 'theme/system_color.dart';
import 'users/unlock_page.dart';
import 'widgets/focus_ring.dart';
import '../webdav_sync.dart';

class DuanjuApp extends StatefulWidget {
  const DuanjuApp({
    super.key,
    required this.repository,
    this.store,
    this.bootstrapError,
    this.onRetry,
    this.television = false,
    this.version = '',
  });
  final AppRepository repository;
  final LocalStore? store;
  final String? bootstrapError;
  final VoidCallback? onRetry;
  final bool television;
  final String version;

  @override
  State<DuanjuApp> createState() => _DuanjuAppState();
}

class _DuanjuAppState extends State<DuanjuApp> with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();
  final _backgroundPlayback = BackgroundPlaybackController();
  Color? _systemColor;
  int? _profileEpoch;
  var _television = false;
  var _phone = false;
  bool? _titleBarDark;
  (Color, bool, bool, bool)? _themeKey;
  CoverBlur? _coverBlur;
  late (ThemeData, ThemeData) _themes;
  WebDavSyncController? _webDavSync;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance
      ..addEarlyKeyEventHandler(_blockKeyboardFocus)
      ..addEarlyKeyEventHandler(_leaveTextField)
      ..addEarlyKeyEventHandler(_scrollPage);
    if (widget.store case final store?) {
      _webDavSync = WebDavSyncController(store);
    }
    _loadSystemColor();
  }

  @override
  void didUpdateWidget(DuanjuApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _webDavSync?.dispose();
      _webDavSync = widget.store == null
          ? null
          : WebDavSyncController(widget.store!);
    }
  }

  @override
  void dispose() {
    FocusManager.instance
      ..removeEarlyKeyEventHandler(_blockKeyboardFocus)
      ..removeEarlyKeyEventHandler(_leaveTextField)
      ..removeEarlyKeyEventHandler(_scrollPage);
    WidgetsBinding.instance.removeObserver(this);
    _backgroundPlayback.dispose();
    _webDavSync?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadSystemColor();
      _webDavSync?.onResumed();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      final controller = _webDavSync;
      if (controller != null) unawaited(controller.onPaused());
    }
    _backgroundPlayback.syncAppLifecycle(state);
  }

  Future<void> _loadSystemColor() async {
    final color = await readSystemColor();
    if (mounted && color != _systemColor) {
      setState(() => _systemColor = color);
    }
  }

  static final _focusKeys = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  KeyEventResult _blockKeyboardFocus(KeyEvent event) {
    if (_television || desktopPlatform) return KeyEventResult.ignored;
    final key = event.logicalKey;
    return key == LogicalKeyboardKey.tab ||
            focusedTextField() == null &&
                !keyboardControlsFocused() &&
                _focusKeys.contains(key)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  KeyEventResult _leaveTextField(KeyEvent event) {
    if ((!_television && !desktopPlatform) || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    final editing = focusedTextField();
    if (focus == null || editing == null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final vertical =
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown;
    if (!_television && vertical && editing.widget.maxLines != 1) {
      return KeyEventResult.ignored;
    }
    if (textFieldKeepsKey(key)) return KeyEventResult.ignored;
    final direction = switch (key) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };
    return direction != null && focus.focusInDirection(direction)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  KeyEventResult _scrollPage(KeyEvent event) {
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final page =
        key == LogicalKeyboardKey.pageUp || key == LogicalKeyboardKey.pageDown;
    final edge =
        key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end;
    if (_television ||
        event is KeyUpEvent ||
        (!page && !edge) ||
        keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboardControlsFocused() ||
        (edge && focusedTextField() != null) ||
        (focusedTextField()?.widget.maxLines ?? 1) != 1) {
      return KeyEventResult.ignored;
    }
    final position = _centerScrollPosition();
    if (position == null) return KeyEventResult.ignored;
    if (edge) {
      final target = key == LogicalKeyboardKey.end
          ? position.maxScrollExtent
          : position.minScrollExtent;
      position.moveTo(target, duration: Motion.medium, curve: Motion.standard);
      return KeyEventResult.handled;
    }
    final forward =
        (key == LogicalKeyboardKey.pageDown) !=
        (position.axisDirection == AxisDirection.up);
    final step = 0.8 * position.viewportDimension * (forward ? 1 : -1);
    position.moveTo(
      (position.pixels + step).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
      duration: Motion.short,
      curve: Motion.standard,
    );
    return KeyEventResult.handled;
  }

  static ScrollPosition? _centerScrollPosition() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return null;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      view.physicalSize.center(Offset.zero) / view.devicePixelRatio,
      view.viewId,
    );
    for (final entry in result.path) {
      if (entry.target
          case RenderViewportBase(offset: final ScrollPosition position)
          when position.axis == Axis.vertical &&
              position.physics is! PageScrollPhysics &&
              position.hasContentDimensions &&
              position.maxScrollExtent > position.minScrollExtent) {
        return position;
      }
    }
    return null;
  }

  KeyEventResult _escape(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final backspace = key == LogicalKeyboardKey.backspace;
    if (key != LogicalKeyboardKey.escape && !backspace) {
      return KeyEventResult.ignored;
    }
    if (backspace && focusedTextField() != null) {
      return KeyEventResult.ignored;
    }
    final context =
        focusedTextField()?.context ??
        FocusManager.instance.primaryFocus?.context;
    if (context == null) return KeyEventResult.ignored;
    const intent = DismissIntent();
    final action = Actions.maybeFind<DismissIntent>(context, intent: intent);
    if (action != null &&
        Actions.of(context).invokeActionIfEnabled(action, intent, context).$1) {
      return KeyEventResult.handled;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator == null || !navigator.canPop()) {
      return KeyEventResult.ignored;
    }
    navigator.maybePop();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    // 只监听配置窄通道：进度保存、追剧更新、下载状态这些高频回调不再
    // 触发 MaterialApp + AppScope + 外壳整棵重建（状态重建隔离）。
    return ListenableBuilder(
      listenable: store?.appConfig ?? const _StaticListenable(),
      builder: (_, _) => _application(store),
    );
  }

  void _resetRoutes(LocalStore? store) {
    final epoch = store?.profileEpoch;
    if (epoch == _profileEpoch) return;
    final previous = _profileEpoch;
    _profileEpoch = epoch;
    if (previous == null) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _navigator.currentState?.popUntil((route) => route.isFirst),
    );
  }

  /// 锁屏、切到电视形态、切换用户资料时，把底部停靠的会话收掉。
  void _syncBackgroundEnvironment(LocalStore? store, bool television) {
    if (!_backgroundPlayback.active) return;
    final locked = store == null || store.locked;
    final profileEpoch = store?.profileEpoch;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _backgroundPlayback.syncEnvironment(
        locked: locked,
        television: television,
        profileEpoch: profileEpoch,
      ),
    );
  }

  Widget _application(LocalStore? store) {
    _resetRoutes(store);
    final formFactor = switch (store?.displayMode) {
      'television' => FormFactor.television,
      'phone' => FormFactor.phone,
      'pad' => FormFactor.pad,
      'window' => desktopPlatform ? FormFactor.window : FormFactor.pad,
      _ => widget.television ? FormFactor.television : null,
    };
    final television = formFactor == FormFactor.television;
    if (television != _television) {
      unawaited(AppDevice.setTelevisionMode(television));
    }
    _television = television;
    _syncBackgroundEnvironment(store, television);
    if (store != null) {
      _coverBlur ??= store.blurCoversButton
          ? CoverBlur.values.byName(store.blurCoversLaunch)
          : CoverBlur.off;
    }
    final coverBlur = _coverBlur ?? CoverBlur.off;
    final systemColor = (store?.followSystemColor ?? true)
        ? _systemColor
        : null;
    final seed =
        systemColor ?? Color((store?.themeColor ?? ThemeColor.orange).seed);
    final pureBlack = store?.pureBlack ?? true;
    final glassDock = store?.glassDock ?? true;
    if ((seed, television, pureBlack, glassDock) != _themeKey) {
      _themeKey = (seed, television, pureBlack, glassDock);
      _themes = (
        AppTheme.build(
          seed,
          Brightness.light,
          television: television,
          quietMotion: !glassDock,
        ),
        AppTheme.build(
          seed,
          Brightness.dark,
          television: television,
          pureBlack: pureBlack,
          quietMotion: !glassDock,
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FocusManager.instance.highlightStrategy = television
          ? FocusHighlightStrategy.alwaysTraditional
          : desktopPlatform
          ? FocusHighlightStrategy.automatic
          : FocusHighlightStrategy.alwaysTouch,
    );
    return MaterialApp(
      navigatorKey: _navigator,
      title: appName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const FocusOutlineScrollBehavior(),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _themes.$1,
      darkTheme: _themes.$2,
      themeMode: AppTheme.mode(store?.themeMode ?? 'dark'),
      builder: (context, child) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        if (dark != _titleBarDark) {
          _titleBarDark = dark;
          unawaited(AppDevice.setTitleBarDark(dark));
        }
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppTheme.systemBars(Theme.of(context).brightness),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, event) => _escape(event),
            child: Shortcuts(
              shortcuts: const {
                SingleActivator(
                  LogicalKeyboardKey.select,
                  includeRepeats: false,
                ): ActivateIntent(),
                SingleActivator(
                  LogicalKeyboardKey.gameButtonA,
                  includeRepeats: false,
                ): ActivateIntent(),
              },
              child: AppScope(
                repository: widget.repository,
                formFactor: formFactor,
                systemColorAvailable: _systemColor != null,
                version: widget.version,
                backgroundPlayback: _backgroundPlayback,
                webDavSync: _webDavSync,
                glassDock: glassDock,
                child: CoverBlurScope(
                  mode: coverBlur,
                  enabled: !television && (store?.blurCoversButton ?? false),
                  everywhere: store?.blurAllCovers ?? false,
                  onToggle: () => setState(
                    () => _coverBlur = coverBlur == CoverBlur.off
                        ? CoverBlur.all
                        : CoverBlur.off,
                  ),
                  child: Builder(
                    builder: (context) {
                      final phone =
                          AppScope.formFactorOf(context) == FormFactor.phone;
                      if (phone != _phone) {
                        _phone = phone;
                        unawaited(AppDevice.setPhoneMode(phone));
                      }
                      return FocusOutlineMotion(
                        child: FocusOutlineLayer(
                          child: FocusTraversalGroup(
                            policy: ReadingOrderTraversalPolicy(
                              requestFocusCallback: revealFocus,
                            ),
                            // 隐藏浏览器挂在导航器外层：验证页盖住整屏，
                            // 落地后自己收起，不影响页面栈。
                            child: WebVerifyHost(child: child!),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      },
      themeAnimationDuration: glassDock ? Motion.long : Motion.short,
      themeAnimationCurve: Motion.standard,
      home: switch (store) {
        null => _BootScreen(
          error: widget.bootstrapError,
          onRetry: widget.onRetry,
        ),
        LocalStore(locked: true) => UnlockPage(store: store),
        _ => DeviceRegistrationGate(
          store: store,
          child: AppShell(key: ValueKey(store.profileEpoch), store: store),
        ),
      },
    );
  }
}

class _BootScreen extends StatelessWidget {
  const _BootScreen({this.error, this.onRetry});
  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 24,
          children: [
            if (error == null) const CircularProgressIndicator(),
            Text(
              error ?? '正在打开$appName',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (error != null && onRetry != null)
              FilledButton(onPressed: onRetry, child: const Text('重新打开')),
          ],
        ),
      ),
    ),
  );
}

/// 没有 store 时的空监听器（启动中 / 启动失败）。
class _StaticListenable extends Listenable {
  const _StaticListenable();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
