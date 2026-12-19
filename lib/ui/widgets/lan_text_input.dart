import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

import '../../lan_text_input_server.dart';
import '../app_scope.dart';
import 'focus_ring.dart';

/// 电视端在链接输入框旁显示的按钮：打开二维码输入页，手机填写后回填。
class LanTextScanButton extends StatelessWidget {
  const LanTextScanButton({
    super.key,
    required this.controller,
    required this.title,
    required this.prompt,
    this.onChanged,
  });

  final TextEditingController controller;
  final String title;
  final String prompt;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    if (!AppScope.of(context).television) return const SizedBox.shrink();
    return FocusRing(
      radius: 999,
      child: OutlinedButton.icon(
        onPressed: () async {
          final text = await showLanTextInputDialog(
            context,
            title: title,
            prompt: prompt,
            initial: controller.text,
          );
          if (!context.mounted || text == null) return;
          controller.text = text;
          controller.selection = TextSelection.collapsed(offset: text.length);
          onChanged?.call();
        },
        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
        icon: const Icon(Icons.qr_code_2_rounded, size: 18),
        label: const Text('手机扫码输入'),
      ),
    );
  }
}

Future<String?> showLanTextInputDialog(
  BuildContext context, {
  required String title,
  required String prompt,
  String initial = '',
}) => showDialog<String>(
  context: context,
  builder: (_) =>
      _LanTextInputDialog(title: title, prompt: prompt, initial: initial),
);

class _LanTextInputDialog extends StatefulWidget {
  const _LanTextInputDialog({
    required this.title,
    required this.prompt,
    required this.initial,
  });

  final String title;
  final String prompt;
  final String initial;

  @override
  State<_LanTextInputDialog> createState() => _LanTextInputDialogState();
}

class _LanTextInputDialogState extends State<_LanTextInputDialog> {
  LanTextInputServer? _server;
  String? _error;
  var _addressIndex = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final server = await LanTextInputServer.start(
        title: widget.title,
        prompt: widget.prompt,
        initial: widget.initial,
      );
      if (!mounted) {
        await server.close();
        return;
      }
      setState(() => _server = server);
      unawaited(
        server.received.then((text) {
          if (mounted) Navigator.pop(context, text);
        }),
      );
    } catch (failure) {
      if (mounted) {
        setState(() => _error = '无法启动局域网接收服务：$failure');
      }
    }
  }

  @override
  void dispose() {
    unawaited(_server?.close());
    super.dispose();
  }

  void _nextAddress() {
    final urls = _server?.urls;
    if (urls == null || urls.length < 2) return;
    setState(() => _addressIndex = (_addressIndex + 1) % urls.length);
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final server = _server;
    final urls = server?.urls ?? const <String>[];
    final currentUrl = urls.isEmpty ? null : urls[_addressIndex % urls.length];

    Widget body;
    if (_error != null) {
      body = Text(_error!, style: TextStyle(color: colors.error));
    } else if (server == null) {
      body = const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (currentUrl == null) {
      body = Text(
        '未检测到局域网地址，请确认电视已连接 Wi-Fi 或有线网络后重试。',
        style: TextStyle(color: colors.onSurfaceVariant),
      );
    } else {
      final qr = Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
        ),
        child: _QrCodeView(data: currentUrl, size: television ? 200 : 180),
      );
      final guide = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Text('用同一局域网下的手机或电脑扫描二维码，在打开的页面里输入后发送，内容会回填到电视输入框。'),
          SelectableText(
            currentUrl,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: colors.primary,
            ),
          ),
          Text(
            '关闭窗口会停止接收；内容仅在当前局域网内传输。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      );
      body = television
          ? SizedBox(
              width: 580,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                spacing: 24,
                children: [
                  qr,
                  Expanded(child: guide),
                ],
              ),
            )
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 16,
                children: [qr, guide],
              ),
            );
    }

    return AlertDialog(
      title: Text('${widget.title} · 扫码输入'),
      content: body,
      actions: [
        if (urls.length > 1)
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: _nextAddress,
              child: Text('切换地址 (${_addressIndex + 1}/${urls.length})'),
            ),
          ),
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
      ],
    );
  }
}

class _QrCodeView extends StatelessWidget {
  const _QrCodeView({required this.data, required this.size});
  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    final code = QrCode(
      payload: QrPayload.fromString(data),
      errorCorrectLevel: QrErrorCorrectLevel.medium,
    );
    final image = QrImage(code);
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _QrCodePainter(image)),
    );
  }
}

class _QrCodePainter extends CustomPainter {
  const _QrCodePainter(this.image);
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final count = image.moduleCount;
    final cell = size.width / count;
    final paint = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.fill;
    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (image.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.3, cell + 0.3),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrCodePainter oldDelegate) => oldDelegate.image != image;
}
