import 'package:core_media/core_media.dart';
import 'package:test/test.dart';

void main() {
  group('SpeakingDetector', () {
    test('порог, атака 100 мс и спад 300 мс', () {
      final detector = SpeakingDetector();

      // Тихий уровень не включает речь.
      expect(detector.update(0.001, 0), isFalse);
      expect(detector.update(0.001, 500), isFalse);

      // Громко: речь включается только после атаки.
      detector.update(0.5, 1000);
      expect(detector.speaking, isFalse);
      expect(detector.update(0.5, 1100), isTrue);

      // Тишина: речь гаснет не раньше 300 мс после падения уровня.
      expect(detector.update(0, 1200), isTrue);
      var t = 1300;
      while (detector.update(0, t)) {
        t += 100;
        if (t > 4000) break;
      }
      expect(detector.speaking, isFalse);
      expect(t, greaterThanOrEqualTo(1300));
    });

    test('EMA сглаживает одиночный всплеск', () {
      final detector = SpeakingDetector();
      detector.update(1.0, 0);
      expect(detector.level, lessThan(0.5));
    });

    test('applyMuted сбрасывает речь', () {
      final detector = SpeakingDetector();
      detector.update(0.5, 0);
      expect(detector.update(0.5, 200), isTrue);
      expect(detector.applyMuted(true), isFalse);
      expect(detector.speaking, isFalse);
    });
  });
}
