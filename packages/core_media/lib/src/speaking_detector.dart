/// Индикатор говорящего по уровню звука из getStats.
///
/// Порог 0.02, атака 100 мс, спад 300 мс, сглаживание EMA α = 0.3.
class SpeakingDetector {
  SpeakingDetector({
    this.threshold = 0.02,
    this.attack = const Duration(milliseconds: 100),
    this.release = const Duration(milliseconds: 300),
    this.alpha = 0.3,
  });

  final double threshold;
  final Duration attack;
  final Duration release;
  final double alpha;

  double _level = 0;
  int? _aboveSince;
  int? _belowSince;
  bool _speaking = false;

  bool get speaking => _speaking;

  double get level => _level;

  /// Обновляет состояние по сырому уровню 0..1.
  bool update(double raw, int nowMs) {
    final value = raw.isFinite ? raw.clamp(0.0, 1.0).toDouble() : 0.0;
    _level = alpha * value + (1 - alpha) * _level;

    if (_level > threshold) {
      _belowSince = null;
      _aboveSince ??= nowMs;
      if (!_speaking &&
          nowMs - _aboveSince! >= attack.inMilliseconds) {
        _speaking = true;
      }
    } else {
      _aboveSince = null;
      _belowSince ??= nowMs;
      if (_speaking && nowMs - _belowSince! >= release.inMilliseconds) {
        _speaking = false;
      }
    }
    return _speaking;
  }

  /// Mute пира берётся из presence: говорящим он быть не может.
  bool applyMuted(bool muted) {
    if (muted) {
      _speaking = false;
      _aboveSince = null;
    }
    return _speaking;
  }

  void reset() {
    _level = 0;
    _aboveSince = null;
    _belowSince = null;
    _speaking = false;
  }
}
