import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

import '../../lan_text_input_server.dart';
import 'focus_ring.dart';

/// 扫码输入弹窗：显示局域网二维码，手机/电脑扫码后填写长地址回填。
///
/// 从 tangguoapp 移植而来，底层复用 guoappxp 已有的 [LanTextInputServer]，
/// 不需要额外的局域网接收服务。所有形态都可用（不再限于电视端），
/// 用于「在线仓库和订阅」里的长订阅地址输入。
Future<String?> showScanInputDialog(
  BuildContext context, {
  required String title,
  required String prompt,
  String initial = '',
}) => showDialog<String>(
  context: context,
  builder: (_) =>
      _ScanInputDialog(title: title, prompt: prompt, initial: initial),
);

class _ScanInputDialog extends StatefulWidget {
  const _ScanInputDialog({
    required this.title,
    required this.prompt,
    required this.initial,
  });

  final String title;
  final String prompt;
  final String initial;

  @override
  State<_ScanInputDialog> createState() => _ScanInputDialogState();
}

class _ScanInputDialogState extends State<_ScanInputDialog> {
  LanTextInputServer? _server;
  String? _error;
  var _addressIndex = 0;
  var _popped = false;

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
          if (!_popped && mounted) {
            _popped = true;
            Navigator.pop(context, text);
          }
        }),
      );
    } catch (failure) {
      if (mounted) setState(() => _error = '无法启动局域网接收服务：$failure');
    }
  }

  @override
  void dispose() {
    unawaited(_server?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final urls = _server?.urls ?? const <String>[];
    final current = urls.isEmpty ? null : urls[_addressIndex % urls.length];
    return AlertDialog(
      scrollable: true,
      title: Text('${widget.title} · 扫码输入'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '手机或电脑连同一 Wi-Fi，扫码后粘贴地址发送，内容会自动回填。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            if (_error != null)
              Text(_error!, style: TextStyle(color: colors.error))
            else if (_server == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (current == null)
              Text(
                '未检测到局域网地址，请确认已连接网络，或改用键盘输入。',
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.error),
              )
            else ...[
              Center(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: _QrCodeView(data: current, size: 200),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                current,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (urls.length > 1) ...[
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    for (var index = 0; index < urls.length; index++)
                      FocusRing(
                        radius: 999,
                        child: ChoiceChip(
                          label: Text(Uri.parse(urls[index]).authority),
                          selected: index == _addressIndex % urls.length,
                          onSelected: (_) =>
                              setState(() => _addressIndex = index),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Text(
                '关闭窗口会停止接收；内容仅在当前局域网内传输。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (urls.length > 1)
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () =>
                  setState(() => _addressIndex = (_addressIndex + 1) % urls.length),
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

/// 长地址输入框旁的扫码按钮，与 tangguoapp 的 [ScanInputButton] 同职责。
class ScanInputButton extends StatelessWidget {
  const ScanInputButton({
    super.key,
    required this.controller,
    required this.title,
    required this.prompt,
    this.onChanged,
    this.label = '扫码输入',
  });

  final TextEditingController controller;
  final String title;
  final String prompt;
  final VoidCallback? onChanged;
  final String label;

  @override
  Widget build(BuildContext context) => FocusRing(
    radius: 999,
    child: OutlinedButton.icon(
      style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
      onPressed: () async {
        final text = await showScanInputDialog(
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
      icon: const Icon(Icons.qr_code_2_rounded, size: 18),
      label: Text(label, maxLines: 1),
    ),
  );
}
