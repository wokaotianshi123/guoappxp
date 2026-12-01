import 'dart:typed_data';

import 'models.dart';

/// 站源是否支持账号登录：清单里声明了 account，且这个源当前可用。
///
/// 通用登录入口（模块页的登录按钮、播放页的「去登录」）都靠它决定要不要显示，
/// 所以不能写死某个站源 id——任何模块声明 account 能力都应该能直接用。
bool sourceAccountAvailable(String source) {
  final site = SourceSite.byId(source);
  return site.available && site.account;
}

/// 注册地址只放行 http/https：交给系统浏览器打开，不允许 script/file 之类。
bool validAccountRegisterUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// 站源自定义的登录表单字段。
///
/// 不同站源的凭证形态差别很大：有的要站点地址 + 账号，有的要访问令牌，有的
/// 只需要一个 cookie。核心把字段表下发给界面，界面按表渲染，不认识的 key 也
/// 照样提交给核心，加字段不需要改客户端。
class SourceAccountField {
  const SourceAccountField({
    required this.key,
    required this.label,
    this.type = 'text',
    this.required = true,
    this.hint = '',
    this.maxLength,
  });

  factory SourceAccountField.fromJson(Map<String, dynamic> json) {
    final key = (json['key'] as String? ?? json['name'] as String? ?? '')
        .trim();
    final label = (json['label'] as String? ?? '').trim();
    final rawType = (json['type'] as String? ?? 'text').trim().toLowerCase();
    final type = switch (rawType) {
      'password' || 'url' || 'multiline' => rawType,
      _ => 'text',
    };
    final maxLength = json['maxLength'];
    return SourceAccountField(
      key: key,
      label: label.isEmpty ? key : label,
      type: type,
      required: json['required'] != false,
      hint: (json['hint'] as String? ?? '').trim(),
      maxLength: maxLength is int && maxLength > 0 ? maxLength : null,
    );
  }

  /// 没声明字段表的老站源按最常见的账号密码渲染。
  static List<SourceAccountField> defaults() => [
    SourceAccountField(key: 'identifier', label: '用户名或邮箱'),
    SourceAccountField(key: 'password', label: '密码', type: 'password'),
  ];

  final String key;
  final String label;
  final String type;
  final bool required;
  final String hint;
  final int? maxLength;

  bool get obscure => type == 'password';
  bool get url => type == 'url';
  bool get multiline => type == 'multiline';
  int get effectiveMaxLength => maxLength ?? (multiline ? 4096 : 128);
}

class SourceAccount {
  const SourceAccount({
    this.loggedIn = false,
    this.name = '',
    this.hint = '',
    this.registerUrl = '',
    this.captcha = '',
    this.guest = false,
    this.fields = const [],
  });

  factory SourceAccount.fromJson(Map<String, dynamic> json) {
    final parsedFields = <SourceAccountField>[];
    final rawFields = json['fields'];
    if (rawFields is List) {
      for (final item in rawFields) {
        if (item is Map) {
          final field = SourceAccountField.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (field.key.isNotEmpty) parsedFields.add(field);
        }
      }
    }
    return SourceAccount(
      loggedIn: json['loggedIn'] == true,
      name: (json['name'] as String? ?? '').trim(),
      hint: (json['hint'] as String? ?? '').trim(),
      registerUrl: (json['registerUrl'] as String? ?? '').trim(),
      captcha: (json['captcha'] as String? ?? '').trim().toLowerCase(),
      guest: json['guest'] == true,
      fields: List.unmodifiable(parsedFields),
    );
  }

  final bool loggedIn;
  final String name;

  /// 表单上方的说明文字，用来提示该站源要填什么。
  final String hint;

  /// 该站源的注册页；为空表示不提供跳转。
  final String registerUrl;

  /// 验证方式：`slider` 表示拼图滑块，其它值（含空）表示登录前不需要验证。
  final String captcha;
  final bool guest;
  final List<SourceAccountField> fields;

  List<SourceAccountField> get effectiveFields =>
      fields.isEmpty ? SourceAccountField.defaults() : fields;

  bool get usesSliderCaptcha => captcha == 'slider';
}

class SliderCaptcha {
  const SliderCaptcha({
    required this.id,
    required this.background,
    required this.template,
    required this.backgroundWidth,
    required this.backgroundHeight,
    required this.templateWidth,
    required this.templateHeight,
  });

  factory SliderCaptcha.fromJson(Map<String, dynamic> json) => SliderCaptcha(
    id: json['id'] as String,
    background: UriData.parse(
      json['backgroundImage'] as String,
    ).contentAsBytes(),
    template: UriData.parse(json['templateImage'] as String).contentAsBytes(),
    backgroundWidth: json['backgroundWidth'] as int,
    backgroundHeight: json['backgroundHeight'] as int,
    templateWidth: json['templateWidth'] as int,
    templateHeight: json['templateHeight'] as int,
  );

  final String id;
  final Uint8List background;
  final Uint8List template;
  final int backgroundWidth;
  final int backgroundHeight;
  final int templateWidth;
  final int templateHeight;
}

class SliderCaptchaPoint {
  const SliderCaptchaPoint(this.x, this.y, this.type, this.t);
  final int x;
  final int y;
  final String type;
  final int t;
  Map<String, Object> toJson() => {'x': x, 'y': y, 'type': type, 't': t};
}

class SliderCaptchaTrack {
  const SliderCaptchaTrack({
    required this.backgroundWidth,
    required this.backgroundHeight,
    required this.templateWidth,
    required this.templateHeight,
    required this.startTime,
    required this.stopTime,
    required this.points,
  });

  final int backgroundWidth;
  final int backgroundHeight;
  final int templateWidth;
  final int templateHeight;
  final int startTime;
  final int stopTime;
  final List<SliderCaptchaPoint> points;

  Map<String, Object> toJson() => {
    'bgImageWidth': backgroundWidth,
    'bgImageHeight': backgroundHeight,
    'templateImageWidth': templateWidth,
    'templateImageHeight': templateHeight,
    'startTime': startTime,
    'stopTime': stopTime,
    'trackList': [for (final point in points) point.toJson()],
  };
}
