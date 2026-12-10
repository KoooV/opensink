import 'package:core_domain/core_domain.dart';
import 'package:core_media/core_media.dart';

import 'test_presence.dart';

/// Сборка CallService на in-memory fakes с управляемыми часами.
class CallHarness {
  CallHarness({
    this.maxParticipants = 6,
    int nowMs = 1000,
  }) : now = nowMs {
    presence = TestPresenceService(localUser: localUser);
    media = FakeMediaSessions();
    devices = FakeAudioDevices();
    controls = FakeMediaControlChannel();
    call = CallService(
      presence: presence,
      media: media,
      topology: MeshTopology(limit: maxParticipants),
      audioDevices: devices,
      controls: controls,
      localUser: localUser,
      sourceFactory: () => FakeAudioSource('default-in'),
      peerIdFor: peerOf,
      config: CallConfig(
        maxParticipants: maxParticipants,
        enableTimers: false,
      ),
      autoplay: autoplay,
      nowMs: () => now,
    );
  }

  final int maxParticipants;
  int now;
  final UserId localUser = const UserId('local');
  final ChannelId channel = const ChannelId('voice-1');
  final AutoplayGate? autoplay = null;
  late final TestPresenceService presence;
  late final FakeMediaSessions media;
  late final FakeAudioDevices devices;
  late final FakeMediaControlChannel controls;
  late final CallService call;

  UserId remote(int index) => UserId('user-$index');

  /// Добавляет удалённого участника в голосовой канал (presence).
  UserId joinRemote(int index, {bool muted = false, bool deafened = false}) {
    final user = remote(index);
    presence.see(
      user,
      voiceChannelId: channel,
      callId: 'call-remote-$index',
      muted: muted,
      deafened: deafened,
    );
    return user;
  }

  Future<void> dispose() async {
    await call.close();
    await presence.close();
    await controls.close();
  }
}
