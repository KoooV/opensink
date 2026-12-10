import 'dart:async';

import 'package:core_domain/core_domain.dart';

import '../peer_link.dart';
import '../rtc/rtc_types.dart';

/// Медиа-сессия одного пира поверх живого [WebRtcPeerLink].
///
/// Второго RTCPeerConnection нет: треки идут в то же соединение.
class PeerMediaSession implements MediaSession {
  PeerMediaSession({required this.peerId, required WebRtcPeerLink link})
    : _link = link {
    _state = _mapState(link.state);
    _audioSubscription = link.remoteAudio.listen((audio) {
      final track = _PeerRemoteAudioTrack(peerId: peerId, audio: audio);
      if (!_tracks.isClosed) _tracks.add(track);
    });
    _stateSubscription = link.stateStream.listen((state) {
      _setState(_mapState(state));
    });
  }

  @override
  final PeerId peerId;

  final WebRtcPeerLink _link;
  final StreamController<RemoteAudioTrack> _tracks =
      StreamController<RemoteAudioTrack>.broadcast();
  final StreamController<MediaSessionState> _states =
      StreamController<MediaSessionState>.broadcast();
  StreamSubscription<RtcRemoteAudio>? _audioSubscription;
  StreamSubscription<PeerLinkState>? _stateSubscription;
  MediaSessionState _state = MediaSessionState.connecting;
  bool _closed = false;

  @override
  MediaSessionState get state => _state;

  @override
  Stream<RemoteAudioTrack> get remoteTracks => _tracks.stream;

  @override
  Stream<MediaSessionState> get states => _states.stream;

  @override
  Future<Result<void, MediaError>> publishMicrophone(AudioSource source) async {
    if (_closed) return const Err(MediaClosed());
    try {
      await _link.addMicrophone(RtcAudioTrackOptions(deviceId: source.id));
      _setState(MediaSessionState.active);
      return const Ok(null);
    } catch (_) {
      _setState(MediaSessionState.failed);
      return Err(MediaNegotiationFailed(peerId));
    }
  }

  @override
  Future<Result<void, MediaError>> stopMicrophone() async {
    if (_closed) return const Err(MediaClosed());
    try {
      await _link.removeMicrophone();
      return const Ok(null);
    } catch (_) {
      return const Err(MediaNegotiationFailed(null));
    }
  }

  @override
  Future<Result<void, MediaError>> applyProfile(AudioProfile profile) async {
    if (_closed) return const Err(MediaClosed());
    try {
      await _link.applyAudioProfile(profile);
      return const Ok(null);
    } catch (_) {
      return Err(MediaNegotiationFailed(peerId));
    }
  }

  @override
  Future<MediaStats?> stats() => _link.mediaStats();

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _audioSubscription?.cancel();
    _audioSubscription = null;
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    _setState(MediaSessionState.closed);
    await _tracks.close();
    await _states.close();
  }

  void _setState(MediaSessionState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  static MediaSessionState _mapState(PeerLinkState state) => switch (state) {
    PeerLinkState.connecting => MediaSessionState.reconnecting,
    PeerLinkState.connected => MediaSessionState.active,
    PeerLinkState.failed => MediaSessionState.failed,
    PeerLinkState.closed => MediaSessionState.closed,
  };
}

class _PeerRemoteAudioTrack implements RemoteAudioTrack {
  _PeerRemoteAudioTrack({required this.peerId, required RtcRemoteAudio audio})
    : id = audio.trackId,
      _audio = audio;

  @override
  final String id;

  @override
  final PeerId peerId;

  final RtcRemoteAudio _audio;
  double _volume = 1.0;

  @override
  Future<void> setVolume(double level) async {
    _volume = level.clamp(0.0, 1.0).toDouble();
    try {
      await _audio.setVolume?.call(_volume);
    } catch (_) {
      // Платформа может не поддерживать громкость трека.
    }
  }
}
