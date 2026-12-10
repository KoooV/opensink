import 'package:core_domain/core_domain.dart';

/// Политика звука: стартовый битрейт по числу участников.
class AudioProfilePolicy {
  const AudioProfilePolicy();

  static const int lowBitrateKbps = 16;
  static const int floorBitrateKbps = 8;

  /// Целевой битрейт на пира: 2 → 32, 3–4 → 28, 5–6 → 24 кбит/с.
  int targetKbps(int participants) {
    if (participants <= 2) return 32;
    if (participants <= 4) return 28;
    return 24;
  }

  AudioProfile profileFor(int participants) {
    return AudioProfile(maxBitrateKbps: targetKbps(participants));
  }

  /// Профиль для заданного битрейта: DTX всегда включён (D8).
  AudioProfile at(KbpsBitrate bitrate, {bool? dtx}) {
    return AudioProfile(
      maxBitrateKbps: bitrate.value,
      dtx: dtx ?? true,
    );
  }
}

/// Обёртка над целым числом, чтобы не смешивать кбит/с с байтами.
class KbpsBitrate {
  const KbpsBitrate(this.value);
  final int value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KbpsBitrate && value == other.value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => '${value}kbps';
}

/// Адаптация битрейта по потерям с гистерезисом.
///
/// Окно — 5 с. Вниз: 2 плохих окна подряд. Вверх: 3 чистых окна.
/// Шаг не чаще 10 с. DTX остаётся включённым.
class BitrateAdaptation {
  BitrateAdaptation({
    required this.policy,
    required this.targetKbps,
    this.window = const Duration(seconds: 5),
    this.minChangeInterval = const Duration(seconds: 10),
    int? startKbps,
  }) : currentKbps = startKbps ?? targetKbps;

  final AudioProfilePolicy policy;
  int targetKbps;
  final Duration window;
  final Duration minChangeInterval;

  int currentKbps;
  int _badWindows = 0;
  int _cleanWindows = 0;
  int _lastChangeMs = -1;

  /// Возвращает новый профиль, если битрейт надо изменить, иначе `null`.
  AudioProfile? sample(double loss, int nowMs) {
    final lossPercent = loss * 100;
    int? proposed;
    var dtx = true;

    if (lossPercent > 15) {
      proposed = AudioProfilePolicy.lowBitrateKbps;
      dtx = true;
      _cleanWindows = 0;
      _badWindows++;
    } else if (lossPercent >= 8) {
      proposed = (currentKbps * 0.5).round();
      dtx = true;
      _cleanWindows = 0;
      _badWindows++;
    } else if (lossPercent >= 3) {
      proposed = (currentKbps * 0.75).round();
      _cleanWindows = 0;
      _badWindows++;
    } else {
      _badWindows = 0;
      _cleanWindows++;
      if (_cleanWindows >= 3 && currentKbps < targetKbps) {
        proposed = targetKbps;
        _cleanWindows = 0;
      }
    }

    if (proposed == null) return null;

    final down = proposed < currentKbps;
    if (down && _badWindows < 2) return null;
    if (_lastChangeMs >= 0 && nowMs - _lastChangeMs < minChangeInterval.inMilliseconds) {
      return null;
    }
    final clamped = proposed.clamp(
      AudioProfilePolicy.floorBitrateKbps,
      targetKbps > currentKbps ? targetKbps : (targetKbps * 2),
    );
    if (clamped == currentKbps) return null;

    currentKbps = clamped;
    _lastChangeMs = nowMs;
    if (down) _badWindows = 0;
    return policy.at(KbpsBitrate(clamped), dtx: dtx);
  }
}
