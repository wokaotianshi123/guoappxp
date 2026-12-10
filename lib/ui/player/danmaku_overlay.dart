import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../danmaku_controller.dart';
import '../../danmaku_models.dart';
import '../../danmaku_style.dart';
import '../../playback_preferences.dart';

const danmakuMaxRows = 64;

class DanmakuFlight {
  const DanmakuFlight(this.item, this.text, this.lane, this.width);
  final DanmakuItem item;
  final String text;
  final int lane;
  final double width;
}

List<DanmakuFlight> planDanmaku(
  List<DanmakuItem> items, {
  required double width,
  required int rows,
  required double Function(String) measure,
  int lifetimeMs = danmakuLifetimeMs,
  double minGap = 24,
}) {
  if (!width.isFinite || width <= 0 || rows < 1) return const [];
  final lanes = List<DanmakuFlight?>.filled(
    rows.clamp(1, danmakuMaxRows),
    null,
  );
  final sorted = items.toList()..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  final seen = <String>{};
  final flights = <DanmakuFlight>[];
  for (final item in sorted) {
    if (item.id.isEmpty ||
        item.text.trim().isEmpty ||
        item.timeMs < 0 ||
        !seen.add(item.id)) {
      continue;
    }
    if (flights.reversed
            .takeWhile(
              (flight) => item.timeMs - flight.item.timeMs < lifetimeMs,
            )
            .length >=
        24) {
      continue;
    }
    final runes = item.text.runes;
    final text =
        String.fromCharCodes(runes.take(100)) + (runes.length > 100 ? '…' : '');
    final size = measure(text).ceilToDouble() + 8;
    final lane = lanes.indexWhere((previous) {
      if (previous == null) return true;
      final gap = item.timeMs - previous.item.timeMs;
      if (gap >= lifetimeMs) return true;
      return (width + previous.width) * gap / lifetimeMs - previous.width >=
              minGap &&
          width - (width + size) * (lifetimeMs - gap) / lifetimeMs >= minGap;
    });
    if (lane < 0) continue;
    final flight = DanmakuFlight(item, text, lane, size);
    lanes[lane] = flight;
    flights.add(flight);
  }
  return flights;
}

TextStyle danmakuTextStyle({
  required double fontSize,
  required DanmakuStyle style,
  bool stroke = false,
}) {
  final weight = style.bold ? FontWeight.w700 : FontWeight.w500;
  final alpha = style.opacity;
  if (stroke) {
    return TextStyle(
      fontSize: fontSize,
      height: 1.2,
      fontWeight: weight,
      foreground: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = style.stroke
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.black.withValues(alpha: alpha),
    );
  }
  return TextStyle(
    fontSize: fontSize,
    height: 1.2,
    fontWeight: weight,
    color: style.color.withValues(alpha: alpha),
    shadows: style.hasShadow
        ? [
            Shadow(
              color: Colors.black.withValues(alpha: .72 * alpha),
              blurRadius: style.shadow,
              offset: Offset(style.shadow * .3, style.shadow * .3),
            ),
          ]
        : null,
  );
}

class DanmakuOverlay extends StatelessWidget {
  const DanmakuOverlay({
    super.key,
    required this.controller,
    required this.video,
    this.fit = VideoFit.auto,
    this.style = const DanmakuStyle(),
  });
  final DanmakuController controller;
  final Size? video;
  final VideoFit fit;
  final DanmakuStyle style;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (!constraints.hasBoundedWidth ||
              !constraints.hasBoundedHeight ||
              constraints.maxWidth <= 0 ||
              constraints.maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          final box = constraints.biggest;
          final shown = (video == null ? VideoFit.auto : fit).size(
            box,
            video ?? const Size(9, 16),
            MediaQuery.devicePixelRatioOf(context),
          );
          final width = math.min(box.width, shown.width);
          final height = math.min(box.height, shown.height);
          final base = width < 600 ? 15.0 : 18.0;
          final scaler = MediaQuery.textScalerOf(
            context,
          ).clamp(maxScaleFactor: 1.1);
          final fontSize = math.min(base * style.scale, height * 0.1);
          final textHeight = scaler.scale(fontSize) * 1.2;
          final decoration =
              style.stroke + (style.hasShadow ? style.shadow * 1.5 : 0);
          final rowHeight = textHeight + math.max(6.0, decoration) + 6.0;
          final rows = ((height * style.coverage.fraction - 8) / rowHeight)
              .floor()
              .clamp(0, danmakuMaxRows);
          return Center(
            child: SizedBox(
              width: width,
              height: height,
              child: ClipRect(
                child: _DanmakuLayer(
                  controller: controller,
                  width: width,
                  rows: rows,
                  rowHeight: rowHeight,
                  fontSize: fontSize,
                  style: style,
                  scaler: scaler,
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _DanmakuLayer extends StatefulWidget {
  const _DanmakuLayer({
    required this.controller,
    required this.width,
    required this.rows,
    required this.rowHeight,
    required this.fontSize,
    required this.style,
    required this.scaler,
  });
  final DanmakuController controller;
  final double width;
  final int rows;
  final double rowHeight;
  final double fontSize;
  final DanmakuStyle style;
  final TextScaler scaler;

  @override
  State<_DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<_DanmakuLayer>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _elapsed = Stopwatch();
  Duration _pulsePeriod = Duration.zero;
  Timer? _pulse;
  Timer? _nextFlight;
  final _clock = ValueNotifier<double>(0);
  Object? _layout;
  List<DanmakuFlight> _schedule = const [];
  int _revision = -1;
  int _anchorMs = 0;
  double _rate = 1;
  bool _visible = false;
  int _dataRevision = -1;
  (int, int) _window = (0, 0);

  int get _lifetimeMs => (danmakuLifetimeMs / widget.style.speed).round();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final refreshRate = View.of(context).display.refreshRate;
    final skip = (refreshRate / 60).floor();
    final period = skip < 2
        ? Duration.zero
        : Duration(microseconds: (1e6 * skip / refreshRate).round());
    if (period == _pulsePeriod) return;
    _pulsePeriod = period;
    _halt();
    _drive();
  }

  @override
  void didUpdateWidget(_DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _revision = -1;
    }
    _sync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _halt();
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  void _changed() {
    if (_sync()) setState(() {});
  }

  bool _sync() {
    final controller = widget.controller;
    var changed = false;
    if (controller.motionRevision != _revision) {
      _revision = controller.motionRevision;
      _anchorMs = controller.positionMs;
      _rate = controller.rate;
      _elapsed
        ..reset()
        ..start();
      _clock.value = _anchorMs.toDouble();
      changed = _moveWindow();
    }
    _drive();
    if (_visible != controller.visible ||
        _dataRevision != controller.dataRevision) {
      _visible = controller.visible;
      _dataRevision = controller.dataRevision;
      changed = true;
    }
    return changed;
  }

  double get _nowMs => _anchorMs + _elapsed.elapsedMicroseconds / 1000 * _rate;

  void _tick([Object? _]) {
    _clock.value = _nowMs;
    if (_moveWindow()) setState(() {});
    _drive();
  }

  void _halt() {
    _ticker.stop();
    _pulse?.cancel();
    _pulse = null;
    _nextFlight?.cancel();
    _nextFlight = null;
  }

  void _drive() {
    final (first, last) = _window;
    final moving = widget.controller.moving && widget.rows > 0;
    if (moving && first < last) {
      _nextFlight?.cancel();
      _nextFlight = null;
      if (_ticker.isActive || _pulse != null) return;
      if (_pulsePeriod == Duration.zero) {
        _ticker.start();
      } else {
        _pulse = Timer.periodic(_pulsePeriod, _tick);
      }
      return;
    }
    _halt();
    if (!moving || last >= _schedule.length) return;
    final wait = (_schedule[last].item.timeMs - _nowMs) / _rate;
    _nextFlight = Timer(
      Duration(milliseconds: math.max(0, wait.ceil())),
      _tick,
    );
  }

  (int, int) _windowAt(double now) {
    var first = 0;
    while (first < _schedule.length &&
        now >= _schedule[first].item.timeMs + _lifetimeMs) {
      first++;
    }
    var last = first;
    while (last < _schedule.length && _schedule[last].item.timeMs <= now) {
      last++;
    }
    return (first, last);
  }

  bool _moveWindow() {
    final window = _windowAt(_clock.value);
    if (window == _window) return false;
    _window = window;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (!controller.visible || widget.rows == 0) {
      return const SizedBox.shrink();
    }
    final style = widget.style;
    final fill = danmakuTextStyle(fontSize: widget.fontSize, style: style);
    final layout = (
      controller,
      controller.dataRevision,
      widget.width,
      widget.rows,
      widget.rowHeight,
      widget.fontSize,
      widget.scaler,
      style,
    );
    if (_layout != layout) {
      _layout = layout;
      _schedule = planDanmaku(
        controller.items,
        width: widget.width,
        rows: widget.rows,
        lifetimeMs: _lifetimeMs,
        minGap: math.max(24.0, widget.scaler.scale(widget.fontSize)),
        measure: (text) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: fill),
            textDirection: TextDirection.ltr,
            textScaler: widget.scaler,
            maxLines: 1,
          )..layout();
          final measured = painter.width;
          painter.dispose();
          return measured;
        },
      );
      _window = _windowAt(_clock.value);
      _drive();
    }
    final outline = style.hasStroke
        ? danmakuTextStyle(
            fontSize: widget.fontSize,
            style: style,
            stroke: true,
          )
        : null;
    final (first, last) = _window;
    return RepaintBoundary(
      // 单层预烘焙画布：所有弹幕画在一个 RenderBox 里，每条预先烘焙成
      // `ui.Image`，逐帧只做 drawImage。原来是每条弹幕一个 Positioned +
      // RepaintBoundary + RenderProxyBox，N 条就是 N 套布局与合成开销。
      child: _DanmakuCanvas(
        clock: _clock,
        schedule: _schedule,
        window: (first, last),
        laneWidth: widget.width,
        rowHeight: widget.rowHeight,
        lifetimeMs: _lifetimeMs,
        fontSize: widget.fontSize,
        style: style,
        fill: fill,
        outline: outline,
        scaler: widget.scaler,
      ),
    );
  }
}

/// 一条弹幕烘焙后的位图。
class _BakedDanmaku {
  _BakedDanmaku({
    required this.image,
    required this.pad,
    required this.width,
    required this.height,
  });

  /// 预渲染好的位图（含描边与阴影的留白）。
  ///
  /// 注意：位图本身是**物理像素**尺寸（烘焙时按 dpr 放大过），
  /// 绘制时必须缩回 [width] × [height] 的逻辑尺寸，否则整条弹幕会被放大
  /// dpr 倍，行距就完全对不上了。
  final ui.Image image;

  /// 位图四周的留白（逻辑像素）。绘制时要把画面左移这么多。
  final double pad;

  /// 位图对应的逻辑宽高（含留白）。
  final double width;
  final double height;
}

class _DanmakuCanvas extends LeafRenderObjectWidget {
  const _DanmakuCanvas({
    required this.clock,
    required this.schedule,
    required this.window,
    required this.laneWidth,
    required this.rowHeight,
    required this.lifetimeMs,
    required this.fontSize,
    required this.style,
    required this.fill,
    required this.outline,
    required this.scaler,
  });

  final ValueListenable<double> clock;
  final List<DanmakuFlight> schedule;
  final (int, int) window;
  final double laneWidth;
  final double rowHeight;
  final int lifetimeMs;
  final double fontSize;
  final DanmakuStyle style;
  final TextStyle fill;
  final TextStyle? outline;
  final TextScaler scaler;

  @override
  _RenderDanmakuCanvas createRenderObject(BuildContext context) =>
      _RenderDanmakuCanvas(
        clock: clock,
        schedule: schedule,
        window: window,
        laneWidth: laneWidth,
        rowHeight: rowHeight,
        lifetimeMs: lifetimeMs,
        fontSize: fontSize,
        style: style,
        fill: fill,
        outline: outline,
        scaler: scaler,
        dpr: MediaQuery.devicePixelRatioOf(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDanmakuCanvas renderObject,
  ) {
    renderObject
      ..clock = clock
      ..schedule = schedule
      ..window = window
      ..laneWidth = laneWidth
      ..rowHeight = rowHeight
      ..lifetimeMs = lifetimeMs
      ..fontSize = fontSize
      ..style = style
      ..fill = fill
      ..outline = outline
      ..scaler = scaler
      ..dpr = MediaQuery.devicePixelRatioOf(context);
  }
}

/// 单层弹幕画布。
///
/// 每条弹幕第一次进入可视窗口时烘焙成 [ui.Image]，之后每一帧只做
/// `drawImage`——不再为每条弹幕建 Widget / RenderObject / RepaintBoundary。
/// 滚出窗口的位图会被回收，内存随并发弹幕数（而不是总弹幕数）增长。
class _RenderDanmakuCanvas extends RenderBox {
  _RenderDanmakuCanvas({
    required ValueListenable<double> clock,
    required List<DanmakuFlight> schedule,
    required (int, int) window,
    required double laneWidth,
    required double rowHeight,
    required int lifetimeMs,
    required double fontSize,
    required DanmakuStyle style,
    required TextStyle fill,
    required TextStyle? outline,
    required TextScaler scaler,
    required double dpr,
  }) : _clock = clock,
       _schedule = schedule,
       _window = window,
       _laneWidth = laneWidth,
       _rowHeight = rowHeight,
       _lifetimeMs = lifetimeMs,
       _fontSize = fontSize,
       _style = style,
       _fill = fill,
       _outline = outline,
       _scaler = scaler,
       _dpr = dpr;

  final _sprites = <String, _BakedDanmaku>{};
  final _fillPainter = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  final _strokePainter = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  final _paint = Paint()..filterQuality = FilterQuality.low;

  ValueListenable<double> _clock;
  set clock(ValueListenable<double> value) {
    if (identical(value, _clock)) return;
    if (attached) _clock.removeListener(markNeedsPaint);
    _clock = value;
    if (attached) _clock.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  List<DanmakuFlight> _schedule;
  set schedule(List<DanmakuFlight> value) {
    if (identical(value, _schedule)) return;
    _schedule = value;
    _clearSprites();
    markNeedsPaint();
  }

  (int, int) _window;
  set window((int, int) value) {
    if (value == _window) return;
    _window = value;
    _evictOutOfWindow();
    markNeedsPaint();
  }

  double _laneWidth;
  set laneWidth(double value) {
    if (value == _laneWidth) return;
    _laneWidth = value;
    markNeedsPaint();
  }

  double _rowHeight;
  set rowHeight(double value) {
    if (value == _rowHeight) return;
    _rowHeight = value;
    markNeedsPaint();
  }

  int _lifetimeMs;
  set lifetimeMs(int value) {
    if (value == _lifetimeMs) return;
    _lifetimeMs = value;
    markNeedsPaint();
  }

  double _fontSize;
  set fontSize(double value) {
    if (value == _fontSize) return;
    _fontSize = value;
    _clearSprites();
    markNeedsPaint();
  }

  DanmakuStyle _style;
  set style(DanmakuStyle value) {
    if (value == _style) return;
    _style = value;
    _clearSprites();
    markNeedsPaint();
  }

  TextStyle _fill;
  set fill(TextStyle value) {
    if (value == _fill) return;
    _fill = value;
    _clearSprites();
    markNeedsPaint();
  }

  TextStyle? _outline;
  set outline(TextStyle? value) {
    if (value == _outline) return;
    _outline = value;
    _clearSprites();
    markNeedsPaint();
  }

  TextScaler _scaler;
  set scaler(TextScaler value) {
    if (value == _scaler) return;
    _scaler = value;
    _clearSprites();
    markNeedsPaint();
  }

  double _dpr;
  set dpr(double value) {
    if (value == _dpr) return;
    _dpr = value;
    _clearSprites();
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _clock.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _clock.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _clock.removeListener(markNeedsPaint);
    _clearSprites();
    _fillPainter.dispose();
    _strokePainter.dispose();
    super.dispose();
  }

  void _clearSprites() {
    for (final sprite in _sprites.values) {
      sprite.image.dispose();
    }
    _sprites.clear();
  }

  /// 滚出可视窗口的位图立刻释放，别让整部剧的弹幕都堆在内存里。
  void _evictOutOfWindow() {
    if (_sprites.isEmpty || _schedule.isEmpty) return;
    final (first, last) = _window;
    if (first >= last) {
      _clearSprites();
      return;
    }
    final alive = <String>{};
    for (var i = first; i < last; i++) {
      alive.add(_schedule[i].item.id);
    }
    _sprites.removeWhere((id, sprite) {
      if (alive.contains(id)) return false;
      sprite.image.dispose();
      return true;
    });
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final (first, last) = _window;
    if (first >= last || _schedule.isEmpty) return;
    final canvas = context.canvas;
    final now = _clock.value;
    final lifetime = _lifetimeMs;
    final laneWidth = _laneWidth;
    final rowHeight = _rowHeight;

    canvas.save();
    canvas.clipRect(offset & size);
    canvas.translate(offset.dx, offset.dy);
    for (var i = first; i < last; i++) {
      final flight = _schedule[i];
      var sprite = _sprites[flight.item.id];
      if (sprite == null) {
        sprite = _bake(flight);
        if (sprite == null) continue;
        _sprites[flight.item.id] = sprite;
      }
      final progress = ((now - flight.item.timeMs) / lifetime).clamp(0.0, 1.0);
      final x = laneWidth - (laneWidth + flight.width) * progress;
      final y = 8.0 + flight.lane * rowHeight;
      // 位图是按 dpr 烘焙的物理像素，这里必须缩回逻辑尺寸再画。
      // 之前直接 drawImage 等于把物理像素当逻辑像素用，整条弹幕被放大 dpr 倍，
      // 行距按逻辑算的，弹幕就互相压住（调到 60% 也只是从 3 倍降到 1.8 倍）。
      canvas.drawImageRect(
        sprite.image,
        Rect.fromLTWH(
          0,
          0,
          sprite.image.width.toDouble(),
          sprite.image.height.toDouble(),
        ),
        Rect.fromLTWH(x - sprite.pad, y - sprite.pad, sprite.width, sprite.height),
        _paint,
      );
    }
    canvas.restore();
  }

  /// 把一条弹幕渲染成位图：描边画一遍、填充再画一遍，整块存下来复用。
  _BakedDanmaku? _bake(DanmakuFlight flight) {
    final outline = _outline;
    _fillPainter
      ..text = TextSpan(text: flight.text, style: _fill)
      ..textScaler = _scaler
      ..layout();
    final textWidth = _fillPainter.width;
    final textHeight = _fillPainter.height;
    if (textWidth <= 0 || textHeight <= 0) return null;
    if (outline != null) {
      _strokePainter
        ..text = TextSpan(text: flight.text, style: outline)
        ..textScaler = _scaler
        ..layout();
    }

    final pad =
        (_style.stroke * 0.5 + (_style.hasShadow ? _style.shadow * 2.5 : 0) + 2)
            .ceilToDouble();
    final logicalW = textWidth + pad * 2;
    final logicalH = textHeight + pad * 2;
    final pixelW = (logicalW * _dpr).ceil().clamp(1, 4096);
    final pixelH = (logicalH * _dpr).ceil().clamp(1, 512);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble()),
    );
    canvas.scale(_dpr, _dpr);
    canvas.translate(pad, pad);
    if (outline != null) _strokePainter.paint(canvas, Offset.zero);
    _fillPainter.paint(canvas, Offset.zero);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(pixelW, pixelH);
    picture.dispose();
    return _BakedDanmaku(
      image: image,
      pad: pad,
      width: logicalW,
      height: logicalH,
    );
  }
}
