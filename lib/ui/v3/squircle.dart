import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Squircle（超椭圆圆角）形状语言，移植自 tangguoapp。
const double squircleExponent = 4;

Path squirclePath(Rect rect, double radius) {
  final r = math.min(radius, rect.shortestSide / 2);
  if (r <= 0) return Path()..addRect(rect);
  const segments = 10;
  const power = 2 / squircleExponent;
  final corners = <(Offset, double)>[
    (Offset(rect.right - r, rect.top + r), -math.pi / 2),
    (Offset(rect.right - r, rect.bottom - r), 0),
    (Offset(rect.left + r, rect.bottom - r), math.pi / 2),
    (Offset(rect.left + r, rect.top + r), math.pi),
  ];
  final path = Path();
  for (var c = 0; c < corners.length; c++) {
    final (center, start) = corners[c];
    for (var i = 0; i <= segments; i++) {
      final t = start + (math.pi / 2) * i / segments;
      final cos = math.cos(t);
      final sin = math.sin(t);
      final point = Offset(
        center.dx + r * cos.sign * math.pow(cos.abs(), power).toDouble(),
        center.dy + r * sin.sign * math.pow(sin.abs(), power).toDouble(),
      );
      if (c == 0 && i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
  }
  return path..close();
}

class SquircleClipper extends CustomClipper<Path> {
  const SquircleClipper(this.radius);
  final double radius;

  @override
  Path getClip(Size size) => squirclePath(Offset.zero & size, radius);

  @override
  bool shouldReclip(SquircleClipper oldClipper) => oldClipper.radius != radius;
}

class SquircleClip extends StatelessWidget {
  const SquircleClip({super.key, required this.radius, required this.child});
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ClipPath(clipper: SquircleClipper(radius), child: child);
}

class SquircleBorder extends ShapeBorder {
  const SquircleBorder({this.radius = 16, this.side = BorderSide.none});
  final double radius;
  final BorderSide side;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      squirclePath(rect.deflate(side.width), radius - side.width);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      squirclePath(rect, radius);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width == 0) return;
    canvas.drawPath(
      squirclePath(rect.deflate(side.width / 2), radius - side.width / 2),
      side.toPaint(),
    );
  }

  @override
  ShapeBorder scale(double t) =>
      SquircleBorder(radius: radius * t, side: side.scale(t));

  @override
  bool operator ==(Object other) =>
      other is SquircleBorder && other.radius == radius && other.side == side;

  @override
  int get hashCode => Object.hash(radius, side);
}
