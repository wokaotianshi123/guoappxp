import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'boss_key.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_files.dart';
import 'js_source/js_source_gateway.dart';
import 'js_source/js_source_service.dart';
import 'media_engine.dart';
import 'py_source/py_source_gateway.dart';
import 'py_source/py_source_service.dart';
import 'local_store.dart';
import 'picture_in_picture.dart';
import 'portable_data.dart';
import 'ui/app.dart';
import 'ui/theme/app_theme.dart';
import 'webview_bridge.dart';
import 'window_frame.dart';
import 'window_on_top.dart';
import 'windows_data_migration.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    // 电视 / 车机的窗口装饰不一定支持 edgeToEdge，设置失败也不该挡住启动。
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setSystemUIOverlayStyle(
        AppTheme.systemBars(Brightness.dark),
      );
    } catch (error) {
      DiaryService.add('[App] 设置系统栏失败：$error');
    }
  }
  if (Platform.isWindows) {
    enablePortableData();
    if (portableDataPath == null) await migrateWindowsData();
    await windowManager.ensureInitialized();
    await rememberWindowFrame();
  }
  if (Platform.isMacOS) {
    await windowManager.ensureInitialized();
    try {
      await windowManager.waitUntilReadyToShow(
        const WindowOptions(
          size: Size(1280, 800),
          minimumSize: desktopMinimumSize,
          center: true,
        ),
        () async {
          await rememberWindowFrame();
          await windowManager.show();
        },
      );
    } catch (_) {}
  }
  if (Platform.isWindows || Platform.isMacOS) {
    await restoreWindowOnTop();
    await restoreBossKey();
  }
  // 媒体引擎（libmpv）不在启动路径上初始化：它同步加载几十 MB 的原生库，
  // 会把首帧拖后几百毫秒。改成首帧渲染完再预热，真正起播前由
  // `MediaEngine.ensureMediaEngine()` 兜底（见 lib/media_engine.dart）。
  // 老电视盒子加载失败也不再卡在 runApp 之前，起播时才显示原因。
  final device = await AppDevice.detect();
  final rendering = Platform.isAndroid
      ? ', 渲染: ${await AppDevice.compatibleRendering() ? 'skia' : 'impeller'}'
      : '';
  DiaryService.add(
    '[App] 应用启动，版本: ${device.version}, '
    '平台: ${Platform.operatingSystem}$rendering',
  );
  runApp(AppBootstrap(device: device));
  // 首帧之后预热，和启动解耦。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    Future<void>.delayed(
      const Duration(milliseconds: 250),
      MediaEngine.prewarm,
    );
  });
}

class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key, this.device = const AppDevice()});
  final AppDevice device;
  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap>
    with WidgetsBindingObserver {
  final repository = NativeRepository();
  LocalStore? store;
  Object? error;
  late AppDevice device = widget.device;
  Timer? _moduleUpdateTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _moduleUpdateTimer?.cancel();
    store?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    DiaryService.add('[App] 生命周期：${state.name}');
    if (state == AppLifecycleState.resumed && Platform.isAndroid) {
      unawaited(_refreshDevice());
    }
    if (!Platform.isIOS) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(
        NativeRepository(
          background: true,
        ).controlDownloads('pauseAll').catchError((Object _) {}),
      );
    }
  }

  Future<void> _refreshDevice() async {
    final detected = await AppDevice.detect(fallback: device);
    if (!mounted ||
        (device.television == detected.television &&
            device.version == detected.version)) {
      return;
    }
    setState(() => device = detected);
  }

  Future<void> _initialize() async {
    setState(() => error = null);
    try {
      // 这五件事互不依赖，全部并行：内核初始化、偏好读取、support 目录、
      // 设备探测、两个沙箱挂载。以前是一条串行链，启动耗时基本等于它们之和。
      final preferencesFuture = SharedPreferences.getInstance();
      final supportFuture = getApplicationSupportDirectory();
      final deviceFuture = _refreshDevice();
      final sandboxesFuture = _attachSandboxes();

      final preferences = await preferencesFuture;
      setCacheDirectoryOverride(preferences.getString(cacheDirectorySetting));
      final repositoryFuture = repository.initialize();
      final support = await supportFuture;
      // 内核起来之后才能登记 Spider 桥（它要从 repository 拿源列表）。
      await repositoryFuture;
      await WebViewBridge.ensureSpiderBridge(repository);
      final local = await LocalStore.open(
        preferences,
        LocalFiles(Directory(path.join(support.path, 'store'))),
      );
      // 把上次保存的无痕模式同步给内核，避免重启后短暂按普通模式落盘。
      unawaited(
        repository
            .syncIncognito(local.incognitoBrowse)
            .catchError((Object _) {}),
      );
      await deviceFuture;
      await sandboxesFuture;
      if (!mounted) return;
      setState(() {
        store = local;
        repository.access = local;
        // 沙箱站源是在 LocalStore 打开之后才挂上的，唤醒一次让源栏重排。
        local.sourcesChanged();
      });
      _startModuleUpdates();
    } catch (failure) {
      if (mounted) setState(() => error = failure);
    }
  }

  void _startModuleUpdates() {
    if (_moduleUpdateTimer != null) return;
    Future<void> check() async {
      final current = store;
      if (current == null || current.locked || !current.hongguoAutoUpdate) {
        return;
      }
      try {
        await repository.updateBundledModules();
      } catch (_) {}
    }

    unawaited(check());
    _moduleUpdateTimer = Timer.periodic(
      const Duration(hours: 6),
      (_) => unawaited(check()),
    );
  }

  /// 两个沙箱互不依赖，并行挂载。
  ///
  /// 失败不该挡启动——沙箱没有脚本时只是一类空站源，内核源照常可用。
  Future<void> _attachSandboxes() async {
    Future<void> attachJs() async {
      try {
        final jsService = JsSourceService();
        await JsSourceGateway.instance.attach(jsService);
        JsSourceService.current ??= jsService;
      } catch (error) {
        DiaryService.add('[JS] 沙箱初始化失败：$error');
      }
    }

    Future<void> attachPy() async {
      try {
        final pyService = PySourceService();
        await PySourceGateway.instance.attach(pyService);
        PySourceService.current ??= pyService;
      } catch (error) {
        DiaryService.add('[PY] 沙箱初始化失败：$error');
      }
    }

    await Future.wait([attachJs(), attachPy()]);
  }

  @override
  Widget build(BuildContext context) => DuanjuApp(
    repository: repository,
    store: store,
    bootstrapError: error?.toString(),
    onRetry: _initialize,
    television: device.television,
    version: device.version,
  );
}
