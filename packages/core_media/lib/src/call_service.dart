import 'dart:async';

import 'package:core_domain/core_domain.dart';

import 'audio_profile_policy.dart';
import 'speaking_detector.dart';

/// Участник звонка: состояние голоса и индикатор речи.
class ParticipantAudio {
  ParticipantAudio({
    required this.userId,
    this.peerId,
    this.muted = false,
    this.deafened = false,
    this.speaking = false,
    this.level = 0,
    this.hasAudio = true,
  });

  final UserId userId;
  final PeerId? peerId;
  bool muted;
  bool deafened;
  bool speaking;
  double level;

  /// `false` — 10 с без входящего звука.
  bool hasAudio;
}

sealed class CallState {
  const CallState();
}

class CallIdle extends CallState {
  const CallIdle();
}

class CallJoining extends CallState {
  const CallJoining(this.channelId);
  final ChannelId channelId;
}

class CallActive extends CallState {
  const CallActive({
    required this.channelId,
    required this.callId,
    required this.participants,
    required this.muted,
    required this.deafened,
  });

  final ChannelId channelId;
  final String callId;
  final Map<UserId, ParticipantAudio> participants;
  final bool muted;
  final bool deafened;

  @override
  String toString() => 'CallActive($channelId, ${participants.length})';
}

class CallReconnecting extends CallState {
  const CallReconnecting({
    required this.channelId,
    required this.peerIds,
    required this.sinceMs,
  });

  final ChannelId channelId;
  final Set<PeerId> peerIds;
  final int sinceMs;

  @override
  String toString() => 'CallReconnecting(${peerIds.length})';
}

class CallLeft extends CallState {
  const CallLeft(this.reason);
  final String reason;
}

/// Настройки звонка; значения D7/D8 — стартовые.
class CallConfig {
  const CallConfig({
    this.maxParticipants = 6,
    this.presenceRefresh = const Duration(seconds: 45),
    this.speakingRelease = const Duration(milliseconds: 300),
    this.audioStallTimeout = const Duration(seconds: 3),
    this.mediaRecoverTimeout = const Duration(seconds: 10),
    this.statsInterval = const Duration(seconds: 2),
    this.enableTimers = true,
  });

  final int maxParticipants;
  final Duration presenceRefresh;
  final Duration speakingRelease;
  final Duration audioStallTimeout;
  final Duration mediaRecoverTimeout;
  final Duration statsInterval;

  /// В тестах таймеры выключены: [CallService.tick] вызывается вручную.
  final bool enableTimers;
}

/// Голосовой канал как комната.
///
/// Чистый Dart: треки и соединения скрыты за [MediaSessions].
/// Join/leave/mute/deafen идут через presence, не через лог.
class CallService {
  CallService({
    required this.presence,
    required this.media,
    required this.topology,
    required this.audioDevices,
    required this.controls,
    required this.localUser,
    required this.sourceFactory,
    this.groupState,
    this.channelLookup,
    this.peerIdFor,
    this.config = const CallConfig(),
    this.policy = const AudioProfilePolicy(),
    this.autoplay,
    int Function()? nowMs,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final PresenceService presence;
  final MediaSessions media;
  final MediaTopology topology;
  final AudioDevices audioDevices;
  final MediaControlChannel controls;
  final UserId localUser;
  final AudioSource Function() sourceFactory;
  final IGroupState? groupState;
  final Channel? Function(ChannelId channelId)? channelLookup;
  final PeerId? Function(UserId userId)? peerIdFor;
  final CallConfig config;
  final AudioProfilePolicy policy;
  final AutoplayGate? autoplay;
  final int Function() _nowMs;

  final StreamController<CallState> _states =
      StreamController<CallState>.broadcast();
  final Map<UserId, ParticipantAudio> _participants =
      <UserId, ParticipantAudio>{};
  final Map<PeerId, SpeakingDetector> _detectors = <PeerId, SpeakingDetector>{};
  final Map<PeerId, int> _lastAudioAt = <PeerId, int>{};
  final Map<PeerId, List<RemoteAudioTrack>> _tracks =
      <PeerId, List<RemoteAudioTrack>>{};
  final Set<PeerId> _restartRequested = <PeerId>{};
  final Set<PeerId> _reconnecting = <PeerId>{};
  final List<StreamSubscription<RemoteAudioTrack>> _trackSubscriptions =
      <StreamSubscription<RemoteAudioTrack>>[];

  CallState _state = const CallIdle();
  MediaError? _lastError;
  ChannelId? _channelId;
  String? _callId;
  AudioSource? _source;
  bool _muted = false;
  bool _deafened = false;
  BitrateAdaptation? _adaptation;
  Timer? _statsTimer;
  Timer? _heartbeatTimer;
  StreamSubscription<IncomingMediaControl>? _controlsSubscription;
  bool _closed = false;

  CallState get state => _state;

  Stream<CallState> get states => _states.stream;

  Map<UserId, ParticipantAudio> get participants =>
      Map<UserId, ParticipantAudio>.unmodifiable(_participants);

  /// Последняя ошибка; сбрасывается новым `join`.
  MediaError? get lastError => _lastError;

  bool get muted => _muted;

  bool get deafened => _deafened;

  AudioProfile get profile => _adaptation == null
      ? policy.profileFor(_participants.length)
      : policy.at(KbpsBitrate(_adaptation!.currentKbps));

  /// Вход в голосовой канал.
  Future<Result<void, MediaError>> join(ChannelId channelId) async {
    if (_closed) return const Err(MediaClosed());
    if (_state is CallJoining || _state is CallActive) {
      return const Err(MediaInvalidState('already in a call'));
    }
    final gate = autoplay;
    if (gate != null && !gate.unlocked) {
      return _fail(const MediaAutoplayBlocked());
    }
    _lastError = null;
    _setState(CallJoining(channelId));

    final group = groupState;
    if (group != null) {
      final snapshot = group.state;
      if (!snapshot.memberIds.contains(localUser)) {
        return _fail(const MediaInvalidState('not a member'));
      }
      if (!snapshot.channelIds.contains(channelId)) {
        return _fail(const MediaInvalidState('channel not found'));
      }
      final channel = channelLookup?.call(channelId);
      if (channel != null && channel.type != 'voice') {
        return _fail(const MediaInvalidState('channel is not voice'));
      }
    }

    final remoteUsers = _usersInChannel(channelId);
    final total = remoteUsers.length + 1;
    if (total > config.maxParticipants) {
      return _fail(MediaCapacityExceeded(config.maxParticipants));
    }

    final peers = <PeerId>{};
    for (final user in remoteUsers) {
      final peer = peerIdFor?.call(user);
      if (peer != null) peers.add(peer);
    }
    final planResult = topology.plan(
      peers,
      const <PeerId, PeerCapabilities>{},
      maxParticipants: config.maxParticipants,
    );
    if (planResult.isErr) {
      final error = planResult.unwrapErr();
      return _fail(
        error is MediaTopologyCapacityExceeded
            ? MediaCapacityExceeded(error.limit)
            : const MediaNotSupported('topology'),
      );
    }
    final plan = planResult.unwrap();

    _channelId = channelId;
    _callId = 'call-${channelId.value}-${_nowMs()}';
    _muted = false;
    _deafened = false;
    _participants.clear();
    _detectors.clear();
    _lastAudioAt.clear();
    _tracks.clear();
    _restartRequested.clear();
    _reconnecting.clear();

    _participants[localUser] = ParticipantAudio(userId: localUser);

    final source = sourceFactory();
    _source = source;
    for (final peer in plan.participants) {
      final opened = await media.open(peer);
      if (opened.isErr) {
        // Relay-only пир: слышимости нет, звонок продолжается.
        _lastError = opened.unwrapErr();
        continue;
      }
      final session = opened.unwrap();
      _detectors[peer] = SpeakingDetector(release: config.speakingRelease);
      _lastAudioAt[peer] = _nowMs();
      _hear(peer, session);
      final mic = await session.publishMicrophone(source);
      if (mic.isErr) _lastError = mic.unwrapErr();
    }

    final profile = policy.profileFor(total);
    _adaptation = BitrateAdaptation(
      policy: policy,
      targetKbps: profile.maxBitrateKbps,
    );
    for (final peer in _detectors.keys) {
      await media.sessionFor(peer)?.applyProfile(profile);
    }

    for (final user in remoteUsers) {
      final info = presence.peers[user];
      final peer = peerIdFor?.call(user);
      _participants[user] = ParticipantAudio(
        userId: user,
        peerId: peer,
        muted: info?.muted ?? false,
        deafened: info?.deafened ?? false,
        hasAudio: peer == null || _detectors.containsKey(peer),
      );
    }

    await presence.setVoiceChannel(channelId);
    await presence.setVoiceState(callId: _callId, muted: false, deafened: false);

    _controlsSubscription ??= controls.incoming.listen(_onControl);
    _startTimers();
    _setState(_activeState());
    return const Ok(null);
  }

  /// Выход из канала. Записей в лог нет.
  Future<void> leave() async {
    if (_state is CallIdle || _state is CallLeft) return;
    _stopTimers();
    await _controlsSubscription?.cancel();
    _controlsSubscription = null;
    for (final subscription in _trackSubscriptions) {
      await subscription.cancel();
    }
    _trackSubscriptions.clear();
    for (final peer in List<PeerId>.of(_detectors.keys)) {
      await media.sessionFor(peer)?.close();
    }
    await _source?.close();
    _source = null;
    await presence.setVoiceChannel(null);
    await presence.setVoiceState(
      clearCall: true,
      muted: false,
      deafened: false,
    );
    _participants.clear();
    _detectors.clear();
    _tracks.clear();
    _channelId = null;
    _callId = null;
    _setState(const CallLeft('left'));
  }

  /// Mute микрофона. Deafen не даёт включить микрофон (D2б).
  Future<void> setMuted(bool muted) async {
    if (_state is! CallActive) return;
    final next = muted || _deafened;
    if (next == _muted) return;
    _muted = next;
    await _applyMic();
    await presence.setVoiceState(muted: _muted);
    _publish();
  }

  /// Deafen глушит приём и микрофон. `false` микрофон не возвращает.
  Future<void> setDeafened(bool deafened) async {
    if (_state is! CallActive) return;
    _deafened = deafened;
    if (deafened) _muted = true;
    await _applyMic();
    await _applyReceiveMute();
    await presence.setVoiceState(muted: _muted, deafened: _deafened);
    _publish();
  }

  /// Один шаг наблюдения: RTP-метрики, речь, адаптация, восстановление.
  Future<void> tick() async {
    if (_state is! CallActive && _state is! CallReconnecting) return;
    final now = _nowMs();

    for (final entry in _detectors.entries.toList()) {
      final peer = entry.key;
      final session = media.sessionFor(peer);
      if (session == null) continue;
      final detector = entry.value;

      if (session.state == MediaSessionState.reconnecting ||
          session.state == MediaSessionState.failed) {
        _reconnecting.add(peer);
      } else if (session.state == MediaSessionState.active) {
        _reconnecting.remove(peer);
      }

      final stats = await session.stats();
      final level = stats?.audioLevel ?? 0;
      final active = level > 0 || (stats?.inboundBitrate ?? 0) > 0;
      if (active) {
        _lastAudioAt[peer] = now;
        _restartRequested.remove(peer);
      }

      final user = _userFor(peer);
      var speaking = detector.update(level, now);
      if (user != null && (_participants[user]?.muted ?? false)) {
        detector.applyMuted(true);
        speaking = false;
      }
      if (user != null) {
        final participant = _participants[user];
        if (participant != null) {
          participant
            ..speaking = speaking
            ..level = detector.level;
        }
      }

      final lastAudio = _lastAudioAt[peer] ?? now;
      if (!active &&
          now - lastAudio >= config.audioStallTimeout.inMilliseconds &&
          !_restartRequested.contains(peer)) {
        final callId = _callId;
        if (callId != null) {
          await controls.send(
            peer,
            MediaControlSignal(
              callId: callId,
              kind: MediaControlKind.trackRestart,
              reason: 'noInboundRtp',
            ),
          );
          _restartRequested.add(peer);
        }
      }
      if (now - lastAudio >= config.mediaRecoverTimeout.inMilliseconds &&
          user != null) {
        _participants[user]?.hasAudio = false;
      }

      final adaptation = _adaptation;
      if (adaptation != null) {
        final next = adaptation.sample(stats?.loss ?? 0, now);
        if (next != null) await session.applyProfile(next);
      }
    }

    if (_reconnecting.isEmpty && _state is CallReconnecting) {
      _setState(_activeState());
    } else if (_reconnecting.isNotEmpty && _state is CallActive) {
      _setState(
        CallReconnecting(
          channelId: _channelId!,
          peerIds: Set<PeerId>.unmodifiable(_reconnecting),
          sinceMs: now,
        ),
      );
    } else {
      _publish();
    }
  }

  void _hear(PeerId peer, MediaSession session) {
    _trackSubscriptions.add(
      session.remoteTracks.listen(
        (track) => _tracks.putIfAbsent(peer, () => <RemoteAudioTrack>[]).add(track),
      ),
    );
  }

  Future<void> _onControl(IncomingMediaControl incoming) async {
    if (incoming.signal.kind != MediaControlKind.trackRestart) return;
    final source = _source;
    if (source == null) return;
    // Перезапуск трека: remove + add; повторное согласование — peer-слой.
    for (final peer in _detectors.keys) {
      final session = media.sessionFor(peer);
      if (session == null) continue;
      await session.stopMicrophone();
      await session.publishMicrophone(source);
    }
  }

  Future<void> _applyMic() async {
    for (final peer in _detectors.keys) {
      final session = media.sessionFor(peer);
      if (session == null) continue;
      if (_muted) {
        await session.stopMicrophone();
      } else {
        final source = _source ??= sourceFactory();
        await session.publishMicrophone(source);
      }
    }
  }

  Future<void> _applyReceiveMute() async {
    final volume = _deafened ? 0.0 : 1.0;
    for (final tracks in _tracks.values) {
      for (final track in tracks) {
        await track.setVolume(volume);
      }
    }
  }

  List<UserId> _usersInChannel(ChannelId channelId) {
    return presence.peers.entries
        .where((entry) => entry.value.voiceChannelId == channelId.value)
        .where((entry) => entry.key != localUser)
        .map((entry) => entry.key)
        .toList(growable: false);
  }

  UserId? _userFor(PeerId peer) {
    for (final entry in _participants.entries) {
      if (entry.value.peerId == peer) return entry.key;
    }
    return null;
  }

  Result<void, MediaError> _fail(MediaError error) {
    _lastError = error;
    _setState(const CallLeft('error'));
    return Err(error);
  }

  CallActive _activeState() => CallActive(
    channelId: _channelId!,
    callId: _callId!,
    participants: Map<UserId, ParticipantAudio>.unmodifiable(_participants),
    muted: _muted,
    deafened: _deafened,
  );

  void _publish() {
    if (_state is CallActive) _setState(_activeState());
  }

  void _setState(CallState next) {
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  void _startTimers() {
    if (!config.enableTimers) return;
    _statsTimer = Timer.periodic(config.statsInterval, (_) => unawaited(tick()));
    _heartbeatTimer = Timer.periodic(
      config.presenceRefresh,
      (_) => unawaited(presence.setVoiceState()),
    );
  }

  void _stopTimers() {
    _statsTimer?.cancel();
    _statsTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  Future<void> close() async {
    if (_closed) return;
    await leave();
    _closed = true;
    await controls.close();
    await topology.close();
    await audioDevices.close();
    await autoplay?.close();
    if (!_states.isClosed) await _states.close();
  }
}
