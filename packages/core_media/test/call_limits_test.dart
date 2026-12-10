import 'package:core_domain/core_domain.dart';
import 'package:core_media/core_media.dart';
import 'package:test/test.dart';

import 'support/call_harness.dart';
import 'support/test_presence.dart';

void main() {
  group('CallService limits', () {
    test('relay-only пир: MediaNoDirectLink, звонок продолжается', () async {
      final harness = CallHarness();
      final userB = harness.joinRemote(2);
      final userC = harness.joinRemote(3);
      harness.media.relayOnly.add(peerOf(userB));

      final result = await harness.call.join(harness.channel);

      expect(result.isOk, isTrue);
      expect(harness.call.state, isA<CallActive>());
      expect(harness.call.lastError, isA<MediaNoDirectLink>());
      final active = harness.call.state as CallActive;
      expect(active.participants[userB]?.hasAudio, isFalse);
      expect(active.participants[userC]?.hasAudio, isTrue);
      expect(harness.presence.localVoiceChannel, harness.channel);
      await harness.dispose();
    });
  });
}
