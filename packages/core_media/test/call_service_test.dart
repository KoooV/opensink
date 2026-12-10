import 'package:core_domain/core_domain.dart';
import 'package:core_media/core_media.dart';
import 'package:test/test.dart';

import 'support/call_harness.dart';
import 'support/test_presence.dart';

void main() {
  group('CallService', () {
    test('join через presence: callId, voiceChannelId, участники', () async {
      final harness = CallHarness();
      final remoteUser = harness.joinRemote(1, muted: true);

      final result = await harness.call.join(harness.channel);

      expect(result.isOk, isTrue);
      expect(harness.call.state, isA<CallActive>());
      expect(harness.presence.localVoiceChannel, harness.channel);
      expect(harness.presence.localCallId, isNotNull);

      final active = harness.call.state as CallActive;
      expect(
        active.participants.keys,
        containsAll(<UserId>[harness.localUser, remoteUser]),
      );
      expect(active.participants[remoteUser]?.muted, isTrue);

      final session =
          harness.media.sessionFor(peerOf(remoteUser)) as FakeMediaSession?;
      expect(session, isNotNull);
      expect(session!.calls, contains('publishMicrophone'));
      expect(session.profiles.single.maxBitrateKbps, 32);
      await harness.dispose();
    });

    test('mute и deafen видны в presence; deafen глушит микрофон', () async {
      final harness = CallHarness();
      final remoteUser = harness.joinRemote(1);
      await harness.call.join(harness.channel);
      final session =
          harness.media.sessionFor(peerOf(remoteUser)) as FakeMediaSession;

      await harness.call.setMuted(true);
      expect(harness.presence.localMuted, isTrue);
      expect(harness.presence.published.last.muted, isTrue);
      expect(session.calls, contains('stopMicrophone'));

      await harness.call.setDeafened(true);
      expect(harness.presence.localDeafened, isTrue);
      expect(harness.presence.localMuted, isTrue);

      // Deafen(false) не возвращает микрофон.
      await harness.call.setDeafened(false);
      expect(harness.presence.localMuted, isTrue);
      expect(harness.call.muted, isTrue);
      await harness.dispose();
    });

    test('leave очищает voiceChannelId и callId; повторный join возможен', () async {
      final harness = CallHarness();
      harness.joinRemote(1);
      await harness.call.join(harness.channel);
      final session =
          harness.media.sessionFor(peerOf(harness.remote(1))) as FakeMediaSession;
      await harness.call.leave();

      expect(harness.call.state, isA<CallLeft>());
      expect(harness.presence.localVoiceChannel, isNull);
      expect(harness.presence.localCallId, isNull);
      expect(session.closed, isTrue);

      final again = await harness.call.join(harness.channel);
      expect(again.isOk, isTrue);
      await harness.dispose();
    });

    test('повторный join во время звонка — MediaInvalidState', () async {
      final harness = CallHarness();
      await harness.call.join(harness.channel);
      final second = await harness.call.join(harness.channel);
      expect(second.isErr, isTrue);
      expect(second.unwrapErr(), isA<MediaInvalidState>());
      await harness.dispose();
    });

    test('7-й участник получает отказ, остальные не меняются', () async {
      final harness = CallHarness();
      for (var i = 1; i <= 6; i++) {
        harness.joinRemote(i);
      }

      final result = await harness.call.join(harness.channel);

      expect(result.isErr, isTrue);
      final error = result.unwrapErr();
      expect(error, isA<MediaCapacityExceeded>());
      expect((error as MediaCapacityExceeded).limit, 6);
      expect(harness.call.state, isA<CallLeft>());
      expect(harness.presence.localVoiceChannel, isNull);
      expect(harness.media.opens, isEmpty);
      await harness.dispose();
    });

    test('autoplay-заглушка блокирует join на web', () async {
      final presence = TestPresenceService(localUser: const UserId('local'));
      final call = CallService(
        presence: presence,
        media: FakeMediaSessions(),
        topology: MeshTopology(),
        audioDevices: FakeAudioDevices(),
        controls: FakeMediaControlChannel(),
        localUser: const UserId('local'),
        sourceFactory: () => FakeAudioSource('mic'),
        config: const CallConfig(enableTimers: false),
        autoplay: FakeAutoplayGate(granted: false),
      );

      final result = await call.join(const ChannelId('voice-1'));
      expect(result.isErr, isTrue);
      expect(result.unwrapErr(), isA<MediaAutoplayBlocked>());
      await call.close();
      await presence.close();
    });
  });
}
