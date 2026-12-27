import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// 片头/片尾跳过（借鉴 FongMi）：全局默认在 PlaybackPreferences，
/// 播放页里调整则按剧记忆，优先于全局默认。

const skipPresetSeconds = [0, 30, 60, 90];
const skipSecondsMax = 600;
const skipStepSeconds = 5;

int clampSkipSeconds(num? value) =>
    (value ?? 0).round().clamp(0, skipSecondsMax);

class SkipRule {
  const SkipRule({this.introSeconds = 0, this.outroSeconds = 0});

  final int introSeconds;
  final int outroSeconds;

  bool get isEmpty => introSeconds <= 0 && outroSeconds <= 0;

  SkipRule copyWith({int? introSeconds, int? outroSeconds}) => SkipRule(
    introSeconds: clampSkipSeconds(introSeconds ?? this.introSeconds),
    outroSeconds: clampSkipSeconds(outroSeconds ?? this.outroSeconds),
  );

  Map<String, dynamic> toJson() => {
    'intro': introSeconds,
    'outro': outroSeconds,
  };

  static SkipRule? fromJson(Object? value) {
    if (value is! Map) return null;
    return SkipRule(
      introSeconds: clampSkipSeconds(value['intro'] as num?),
      outroSeconds: clampSkipSeconds(value['outro'] as num?),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SkipRule &&
      other.introSeconds == introSeconds &&
      other.outroSeconds == outroSeconds;

  @override
  int get hashCode => Object.hash(introSeconds, outroSeconds);
}

enum SkipAction { none, seekIntro, advanceOutro, stopOutro }

/// 纯函数：根据当前位置/时长与本集已触发标记决定跳过动作。
///
/// - 时长未知（duration<=0）与音频不触发；
/// - 片头只在未触发且位置还在片头内时 seek 到片头结束，手动拖回
///   片头内不会重复跳（introDone 由调用方在触发或自然播过片头后置位）；
/// - 片尾在剩余时长 <= 片尾秒数时触发，有下一集则连播，否则停止；
///   时长本身不大于片尾秒数时不触发，避免短视频一开播就被跳完；
/// - 片头秒数不小于时长时不触发，避免 seek 到结尾之外。
SkipAction evaluateSkip({
  required double positionSeconds,
  required double durationSeconds,
  required SkipRule rule,
  required bool introDone,
  required bool outroDone,
  required bool audio,
  required bool hasNext,
}) {
  if (audio || durationSeconds <= 0 || positionSeconds < 0) {
    return SkipAction.none;
  }
  final outro = rule.outroSeconds;
  if (!outroDone &&
      outro > 0 &&
      durationSeconds > outro &&
      positionSeconds > 0 &&
      durationSeconds - positionSeconds <= outro) {
    return hasNext ? SkipAction.advanceOutro : SkipAction.stopOutro;
  }
  final intro = rule.introSeconds;
  if (!introDone &&
      intro > 0 &&
      intro < durationSeconds &&
      positionSeconds < intro) {
    return SkipAction.seekIntro;
  }
  return SkipAction.none;
}

/// 每剧片头/片尾记忆，存 SharedPreferences 旁路键（与 playLineOf 同模式，
/// 不进用户 settings 文件，避免与并行改动冲突）。键含 source 防不同站源
/// 相同 drama id 串扰；最多保留最近 [capacity] 部。
class SkipMemory {
  SkipMemory(this.preferences);

  final SharedPreferences preferences;

  static const _key = 'skipSegments.v1';
  static const capacity = 500;

  static String keyOf(Drama drama) => '${drama.source}:${drama.id}';

  Map<String, dynamic> _read() {
    try {
      final decoded = jsonDecode(preferences.getString(_key) ?? '{}');
      return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
    } catch (_) {
      return {};
    }
  }

  SkipRule? ruleOf(Drama drama) => SkipRule.fromJson(_read()[keyOf(drama)]);

  Future<void> save(Drama drama, SkipRule rule) async {
    final rows = _read()..remove(keyOf(drama));
    rows[keyOf(drama)] = rule.toJson();
    while (rows.length > capacity) {
      rows.remove(rows.keys.first);
    }
    await preferences.setString(_key, jsonEncode(rows));
  }

  Future<void> clear(Drama drama) async {
    final rows = _read()..remove(keyOf(drama));
    await preferences.setString(_key, jsonEncode(rows));
  }
}
