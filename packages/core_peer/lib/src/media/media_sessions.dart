import 'dart:async';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_protocol/core_protocol.dart';

import '../config.dart';
import '../peer_link.dart';
import '../transport.dart';
import 'peer_media_session.dart';

/// Реализация [MediaSessions] поверх прямых линков [WebRtcTransport].
class WebRtcMediaSessions implements MediaSessions {
  WebRtcMediaSessions(this._transport);

  final WebRtcTransport _transport;
  final Map<PeerId, PeerMediaSession> _sessions = <PeerId, PeerMediaSession>{};

  @override
  MediaSession? sessionFor(PeerId peerId) => _sessions[peerId];

  @override
  Future<Result<MediaSession, MediaError>> open(PeerId peerId) async {
    final existing = _sessions[peerId];
    if (existing != null) return Ok(existing);

    var link = _transport.linkFor(peerId);
    if (link == null) {
      try {
        await _transport.connect(peerId);
        link = _transport.linkFor(peerId);
      } catch (_) {
        return Err(MediaNoDirectLink(peerId));
      }
    }
    if (link is! WebRtcPeerLink) {
      return const Err(MediaNotSupported('directLink'));
    }
    final session = PeerMediaSession(peerId: peerId, link: link);
    _sessions[peerId] = session;
    return Ok(session);
  }

  @override
  Future<void> close() async {
    for (final session in _sessions.values) {
      await session.close();
    }
    _sessions.clear();
  }
}

/// Адресные медиа-команды по control-каналу.
class WebRtcMediaControlChannel implements MediaControlChannel {
  WebRtcMediaControlChannel(this._transport);

  final WebRtcTransport _transport;
  final StreamController<IncomingMediaControl> _incoming =
      StreamController<IncomingMediaControl>.broadcast();
  final Map<PeerId, StreamSubscription<Incoming>> _subscriptions =
      <PeerId, StreamSubscription<Incoming>>{};

  @override
  Stream<IncomingMediaControl> get incoming => _incoming.stream;

  @override
  Future<Result<void, MediaError>> send(
    PeerId peerId,
    MediaControlSignal signal,
  ) async {
    _watch(peerId);
    final message = MediaControl(
      callId: signal.callId,
      kind: switch (signal.kind) {
        MediaControlKind.trackRestart => MediaControlType.trackRestart,
        MediaControlKind.profileChange => MediaControlType.profileChange,
      },
      maxBitrateKbps: signal.maxBitrateKbps ?? 0,
      reason: signal.reason ?? '',
    );
    try {
      await _transport.send(peerId, message.toBytes());
      return const Ok(null);
    } catch (_) {
      return Err(MediaNegotiationFailed(peerId));
    }
  }

  void _watch(PeerId peerId) {
    if (_subscriptions.containsKey(peerId)) return;
    final link = _transport.linkFor(peerId);
    if (link == null) return;
    _subscriptions[peerId] = link.incoming.listen((incoming) {
      if (incoming.channel != PeerChannels.control) return;
      final MediaControl message;
      try {
        final bytes = incoming.bytes is Uint8List
            ? incoming.bytes as Uint8List
            : Uint8List.fromList(incoming.bytes);
        message = MediaControl.fromBytes(bytes);
      } catch (_) {
        // Не медиа-сообщение: на control-канале есть и другие payload.
        return;
      }
      if (message.callId.isEmpty) return;
      if (!_incoming.isClosed) {
        _incoming.add(
          IncomingMediaControl(
            from: peerId,
            signal: MediaControlSignal(
              callId: message.callId,
              kind: switch (message.kind) {
                MediaControlType.trackRestart => MediaControlKind.trackRestart,
                MediaControlType.profileChange =>
                  MediaControlKind.profileChange,
                _ => MediaControlKind.trackRestart,
              },
              maxBitrateKbps: message.maxBitrateKbps == 0
                  ? null
                  : message.maxBitrateKbps,
              reason: message.reason.isEmpty ? null : message.reason,
            ),
          ),
        );
      }
    });
  }

  @override
  Future<void> close() async {
    for (final subscription in _subscriptions.values) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _incoming.close();
  }
}
