import 'package:core_domain/core_domain.dart';
import 'package:core_media/core_media.dart';
import 'package:test/test.dart';

import 'support/call_harness.dart';
import 'support/test_presence.dart';

void main() {
  group('CallService recovery', () {
    test('4 пира: обрыв B восстанавливается без повторного join', () async {
      final harness = CallHarness(nowMs: 1000);
      final userA = harness.joinRemote(1);
      final userB = harness.joinRemote(2);
      final userC = harness.joinRemote(3);

      final joined = await harness.call.join(harness.channel);
      expect(joined.isOk, isTrue);
      final peerB = peerOf(userB);
      final sessionB = harness.media.sessionFor(peerB) as FakeMediaSession;
      sessionB.setState(MediaSessionState.active);
      // A и C слышны: у них есть входящий звук.
      for (final user in <UserId>[userA, userC]) {
        final session =
            harness.media.sessionFor(peerOf(user)) as FakeMediaSession;
        session
          ..setState(MediaSessionState.active)
          ..setStats(
            MediaStats(timestampMs: harness.now, audioLevel: 0.3),
          );
      }
      await harness.call.tick();

      // Обрыв линка B.
      sessionB.dropLink();
      await harness.call.tick();
      expect(harness.call.state, isA<CallReconnecting>());
      expect((harness.call.state as CallReconnecting).peerIds, <PeerId>{peerB});

      // 3 с без входящего RTP: просьба перезапустить трек, только B.
      harness.now = 4500;
      await harness.call.tick();
      expect(harness.controls.sent.length, 1);
      expect(harness.controls.sent.single.$1, peerB);
      expect(
        harness.controls.sent.single.$2.kind,
        MediaControlKind.trackRestart,
      );

      // Звук вернулся: сессия активна, звонок снова Active.
      sessionB
        ..setState(MediaSessionState.active)
        ..setStats(
          MediaStats(
            timestampMs: harness.now,
            audioLevel: 0.6,
            inboundBitrate: 24000,
          ),
        );
      harness.now = 5000;
      await harness.call.tick();
      expect(harness.call.state, isA<CallActive>());
      expect(
        (harness.call.state as CallActive).participants[userA]?.hasAudio,
        isTrue,
      );
      expect((harness.call.state as CallActive).participants[userC]?.hasAudio,
          isTrue);
      expect((harness.call.state as CallActive).participants[userB]?.hasAudio,
          isTrue);

      // Повторного open не было: одна медиа-сессия на пира.
      expect(harness.media.opens.where((peer) => peer == peerB).length, 1);
      await harness.dispose();
    });

    test('10 с без звука: пир помечен «звук недоступен», звонок жив', () async {
      final harness = CallHarness(nowMs: 1000);
      final userB = harness.joinRemote(2);
      await harness.call.join(harness.channel);
      final peerB = peerOf(userB);
      final sessionB = harness.media.sessionFor(peerB) as FakeMediaSession;
      sessionB.setState(MediaSessionState.active);

      harness.now = 12000;
      await harness.call.tick();

      final active = harness.call.state;
      expect(active, isA<CallActive>());
      expect(
        (active as CallActive).participants[userB]?.hasAudio,
        isFalse,
      );
      await harness.dispose();
    });

    test('входящий trackRestart перезапускает локальный микрофон', () async {
      final harness = CallHarness(nowMs: 1000);
      final userB = harness.joinRemote(2);
      await harness.call.join(harness.channel);
      final sessionB = harness.media.sessionFor(peerOf(userB)) as FakeMediaSession;
      sessionB.calls.clear();

      harness.controls.emit(
        peerOf(userB),
        const MediaControlSignal(
          callId: 'call-remote-2',
          kind: MediaControlKind.trackRestart,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(sessionB.calls, <String>['stopMicrophone', 'publishMicrophone']);
      await harness.dispose();
    });
  });
}
