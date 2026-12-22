import 'dart:ui';

import 'package:flutter/material.dart';

import '../app_scope.dart';

/// 糖果布局设计令牌（移植自 tangguoapp 的 V3 令牌）：暖黑氛围底、
/// 白色胶囊主按钮、玻璃分组卡片、顶部圆形图标组。
abstract final class V3 {
  static const bgPrimary = Color(0xFF17120F);
  static const bgCard = Color(0xFF241D19);
  static const bgSecondary = bgCard;
  static const bgTertiary = Color(0xFF322922);
  static const glass = Color(0xB3241D19);
  static const textPrimary = Color(0xFFFFFFFF);
  static const textSecondary = Color(0xFFD8D2CC);
  static const textTertiary = Color(0xFFA79E96);
  static const borderDefault = Color(0xFF3A322B);
  static const rating = Color(0xFFF5B544);
  static const pillWhite = Color(0xE0FFFFFF);
  static const onPillWhite = Color(0xFF111111);
  static const glassCard = Color(0x17FFFFFF);
  static const glassCardBorder = Color(0x1AFFFFFF);
  static const circleButton = Color(0x66000000);
  static const switchOn = Color(0xFF34C759);
  static const ambientWarm = Color(0xFF2A1D16);
  static const glassBlur = 18.0;

  static const radiusPoster = 16.0;
  static const radiusCard = 24.0;
  static const radiusButton = 999.0;
  static const radiusChip = 999.0;
  static const radiusPill = 999.0;
  static const radiusSheet = 28.0;
  static const radiusBadge = 6.0;
  static const fontBadge = 10.0;

  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;

  static const short = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 250);
  static const long = Duration(milliseconds: 350);
  static const ease = Curves.easeOutCubic;

  static const focusScale = 1.05;
  static const focusStroke = 2.0;
  static const focusGlowAlpha = 0.45;

  static const opacityGlass = 0.72;
  static const opacityChipIdle = 0.08;
  static const opacityChipBorder = 0.16;
  static const opacityBadge = 0.42;
  static const opacityBorder = 0.10;

  static const fontDisplay = 28.0;
  static const fontHeroTitle = 29.0;
  static const fontRailTitle = 20.0;
  static const fontCardTitle = 15.0;
  static const fontCardSub = 12.0;
  static const cardTitleLineHeight = 1.28;
  static const cardSubLineHeight = 1.28;
  static const coverCaptionGap = 8.0;
  static const cardTitleSubGap = 2.0;
  static const headerCircleSize = 36.0;
  static const fontChip = 12.0;

  static const fontBody = 14.0;
  static const fontBodySmall = 13.0;
  static const fontTitle = 20.0;

  static const railGap = 14.0;
  static const cardGap = 11.0;
  static const sectionGap = 26.0;

  static const chipHeight = 30.0;
  static const chipRowHeight = 34.0;
  static const chipPaddingH = 13.0;
  static const chipGap = 8.0;

  static const buttonHeight = 46.0;
  static const fontButton = 15.0;
  static const buttonPaddingH = 20.0;
  static const mediumButtonHeight = 40.0;
  static const fontMediumButton = 14.0;
  static const mediumButtonPaddingH = 18.0;

  static double pageInset(FormFactor form) => switch (form) {
    FormFactor.phone => lg,
    FormFactor.pad => xxl,
    FormFactor.television => 40,
    FormFactor.window => xxl,
  };

  static TextStyle titleLg(BuildContext context) => const TextStyle(
    fontSize: fontTitle,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    color: textPrimary,
  );

  static TextStyle bodyLg(BuildContext context) =>
      const TextStyle(fontSize: fontBody, height: 1.5, color: textSecondary);

  static TextStyle caption(BuildContext context) =>
      const TextStyle(fontSize: 12, height: 1.35, color: textTertiary);
}

/// 糖果布局枚举：本地只存字符串值，兼容旧设置。
enum HomeLayout {
  xiaoguo('xiaoguo'),
  tangguo('tangguo');

  const HomeLayout(this.value);
  final String value;

  static HomeLayout parse(String? value) =>
      value == tangguo.value ? tangguo : xiaoguo;
}

/// 糖果毛玻璃容器：背景模糊 + 半透明表面 + 细描边（移植自 tangguoapp V3Glass）。
class V3Glass extends StatelessWidget {
  const V3Glass({
    super.key,
    required this.child,
    this.radius = 20,
    this.color,
    this.borderColor,
    this.blur = V3.glassBlur,
  });

  final Widget child;
  final double radius;
  final Color? color;
  final Color? borderColor;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final surface = Container(
      decoration: BoxDecoration(
        color: color ?? V3.glass,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color:
              borderColor ?? Colors.white.withValues(alpha: V3.opacityBorder),
        ),
      ),
      child: child,
    );
    if (blur <= 0) return surface;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: surface,
      ),
    );
  }
}
