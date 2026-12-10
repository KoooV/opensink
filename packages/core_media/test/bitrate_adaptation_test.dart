import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_media/core_media.dart';
import 'package:test/test.dart';

void main() {
  group('AudioProfilePolicy', () {
    test('таблица битрейтов 32/28/24', () {
      const policy = AudioProfilePolicy();
      expect(policy.targetKbps(2), 32);
      expect(policy.targetKbps(3), 28);
      expect(policy.targetKbps(4), 28);
      expect(policy.targetKbps(5), 24);
      expect(policy.targetKbps(6), 24);
      expect(policy.profileFor(4).dtx, isTrue);
      expect(policy.profileFor(4).fec, isTrue);
    });
  });

  group('BitrateAdaptation', () {
    test('средние потери: 2 окна вниз, шаг не чаще 10 с', () {
      final adaptation = BitrateAdaptation(
        policy: const AudioProfilePolicy(),
        targetKbps: 32,
      );

      expect(adaptation.sample(0.05, 0), isNull);
      final down = adaptation.sample(0.05, 5000);
      expect(down, isNotNull);
      expect(down!.maxBitrateKbps, 24);
      expect(down.dtx, isTrue);

      // Окно сразу после шага не меняет битрейт.
      expect(adaptation.sample(0.05, 10000), isNull);
    });

    test('сильные потери: 16 кбит/с и DTX', () {
      final adaptation = BitrateAdaptation(
        policy: const AudioProfilePolicy(),
        targetKbps: 32,
      );
      adaptation.sample(0.2, 0);
      final down = adaptation.sample(0.2, 5000);
      expect(down?.maxBitrateKbps, AudioProfilePolicy.lowBitrateKbps);
      expect(down?.dtx, isTrue);
    });

    test('три чистых окна возвращают целевой битрейт', () {
      final adaptation = BitrateAdaptation(
        policy: const AudioProfilePolicy(),
        targetKbps: 32,
        startKbps: 24,
      );
      expect(adaptation.sample(0, 0), isNull);
      expect(adaptation.sample(0, 5000), isNull);
      final up = adaptation.sample(0, 20000);
      expect(up?.maxBitrateKbps, 32);
    });

    test('DTX остаётся включённым при любом шаге', () {
      final adaptation = BitrateAdaptation(
        policy: const AudioProfilePolicy(),
        targetKbps: 32,
      );
      adaptation.sample(0.1, 0);
      final down = adaptation.sample(0.1, 5000);
      expect(down?.dtx, isTrue);
      expect(down!.fec, isTrue);
    });

    test('CallService применяет профиль через applyProfile', () async {
      final session = FakeMediaSession(
        peerId: PeerId(Uint8List.fromList(<int>[1])),
      );
      final profile = AudioProfile(maxBitrateKbps: 16);
      expect((await session.applyProfile(profile)).isOk, isTrue);
      expect(session.calls.single, 'applyProfile:16');
      await session.close();
    });
  });
}
