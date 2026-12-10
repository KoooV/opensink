import 'package:meta/meta.dart';

import '../result.dart';
import 'identifiers.dart';

/// Вид медиа-трека. Слой 11 — только звук.
enum MediaTrackKind { audio }

/// Состояние медиа-сессии с одним пиром.
enum MediaSessionState { connecting, active, reconnecting, failed, closed }

/// Ошибки медиа-слоя. Сообщения без секретов и без SDP.
sealed class MediaError {
  const MediaError();
}

class MediaNotSupported extends MediaError {
  const MediaNotSupported(this.feature);
  final String feature;
  @override
  String toString() => 'MediaNotSupported($feature)';
}

class MediaNoDirectLink extends MediaError {
  const MediaNoDirectLink(this.peerId);
  final PeerId peerId;
  @override
  String toString() => 'MediaNoDirectLink($peerId)';
}

class MediaCapacityExceeded extends MediaError {
  const MediaCapacityExceeded(this.limit);
  final int limit;
  @override
  String toString() => 'MediaCapacityExceeded($limit)';
}

class MediaDeviceUnavailable extends MediaError {
  const MediaDeviceUnavailable(this.deviceId);
  final String? deviceId;
  @override
  String toString() => 'MediaDeviceUnavailable(${deviceId ?? "default"})';
}

class MediaAutoplayBlocked extends MediaError {
  const MediaAutoplayBlocked();
  @override
  String toString() => 'MediaAutoplayBlocked';
}

class MediaNegotiationFailed extends MediaError {
  const MediaNegotiationFailed(this.peerId);
  final PeerId? peerId;
  @override
  String toString() => 'MediaNegotiationFailed($peerId)';
}

class MediaClosed extends MediaError {
  const MediaClosed();
  @override
  String toString() => 'MediaClosed';
}

class MediaInvalidState extends MediaError {
  const MediaInvalidState(this.reason);
  final String reason;
  @override
  String toString() => 'MediaInvalidState($reason)';
}

/// Профиль звука: кодек Opus, потолок битрейта и обработка сигнала.
@immutable
class AudioProfile {
  const AudioProfile({
    required this.maxBitrateKbps,
    this.dtx = true,
    this.fec = true,
    this.echoCancellation = true,
    this.noiseSuppression = true,
    this.autoGainControl = true,
    this.channels = 1,
    this.sampleRateHz = 48000,
    this.frameMs = 20,
  });

  final int maxBitrateKbps;
  final bool dtx;
  final bool fec;
  final bool echoCancellation;
  final bool noiseSuppression;
  final bool autoGainControl;
  final int channels;
  final int sampleRateHz;
  final int frameMs;

  AudioProfile copyWith({
    int? maxBitrateKbps,
    bool? dtx,
    bool? fec,
    bool? echoCancellation,
    bool? noiseSuppression,
    bool? autoGainControl,
  }) {
    return AudioProfile(
      maxBitrateKbps: maxBitrateKbps ?? this.maxBitrateKbps,
      dtx: dtx ?? this.dtx,
      fec: fec ?? this.fec,
      echoCancellation: echoCancellation ?? this.echoCancellation,
      noiseSuppression: noiseSuppression ?? this.noiseSuppression,
      autoGainControl: autoGainControl ?? this.autoGainControl,
      channels: channels,
      sampleRateHz: sampleRateHz,
      frameMs: frameMs,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AudioProfile &&
          maxBitrateKbps == other.maxBitrateKbps &&
          dtx == other.dtx &&
          fec == other.fec &&
          echoCancellation == other.echoCancellation &&
          noiseSuppression == other.noiseSuppression &&
          autoGainControl == other.autoGainControl &&
          channels == other.channels &&
          sampleRateHz == other.sampleRateHz &&
          frameMs == other.frameMs;

  @override
  int get hashCode => Object.hash(
    maxBitrateKbps,
    dtx,
    fec,
    echoCancellation,
    noiseSuppression,
    autoGainControl,
    channels,
    sampleRateHz,
    frameMs,
  );

  @override
  String toString() => 'AudioProfile(${maxBitrateKbps}kbps, dtx=$dtx)';
}

/// Снимок RTP-метрик одного пира.
@immutable
class MediaStats {
  const MediaStats({
    required this.timestampMs,
    this.loss = 0,
    this.jitterMs = 0,
    this.rttMs = 0,
    this.inboundBitrate = 0,
    this.audioLevel = 0,
  });

  /// Доля потерь 0.0–1.0 (не проценты).
  final double loss;
  final double jitterMs;
  final double rttMs;
  final int inboundBitrate;
  final double audioLevel;
  final int timestampMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaStats &&
          timestampMs == other.timestampMs &&
          loss == other.loss &&
          jitterMs == other.jitterMs &&
          rttMs == other.rttMs &&
          inboundBitrate == other.inboundBitrate &&
          audioLevel == other.audioLevel;

  @override
  int get hashCode =>
      Object.hash(timestampMs, loss, jitterMs, rttMs, inboundBitrate, audioLevel);

  @override
  String toString() => 'MediaStats(loss=$loss, level=$audioLevel)';
}

/// Локальный источник звука (микрофон). Открывает platform-слой.
abstract class AudioSource {
  String get id;

  Future<void> close();
}

/// Непрозрачный удалённый аудио-трек: ядро не читает его содержимое.
abstract class RemoteAudioTrack {
  String get id;

  PeerId get peerId;

  /// Громкость 0..1.
  Future<void> setVolume(double level);
}

/// Медиа-сессия с одним пиром поверх существующего PeerLink.
abstract class MediaSession {
  PeerId get peerId;

  MediaSessionState get state;

  Stream<RemoteAudioTrack> get remoteTracks;

  Stream<MediaSessionState> get states;

  Future<Result<void, MediaError>> publishMicrophone(AudioSource source);

  Future<Result<void, MediaError>> stopMicrophone();

  Future<Result<void, MediaError>> applyProfile(AudioProfile profile);

  Future<MediaStats?> stats();

  Future<void> close();
}

/// Управление медиа на стороне пира: перезапуск трека и смена профиля.
abstract class MediaSessions {
  /// `null` — прямого линка нет (только relay).
  MediaSession? sessionFor(PeerId peerId);

  Future<Result<MediaSession, MediaError>> open(PeerId peerId);

  Future<void> close();
}

/// Команда медиа-контроля, адресованная одному пиру.
enum MediaControlKind { trackRestart, profileChange }

@immutable
class MediaControlSignal {
  const MediaControlSignal({
    required this.callId,
    required this.kind,
    this.maxBitrateKbps,
    this.reason,
  });

  final String callId;
  final MediaControlKind kind;
  final int? maxBitrateKbps;
  final String? reason;

  @override
  String toString() => 'MediaControlSignal($kind, callId=$callId)';
}

@immutable
class IncomingMediaControl {
  const IncomingMediaControl({required this.from, required this.signal});

  final PeerId from;
  final MediaControlSignal signal;
}

/// control-канал для медиа: адресные команды без эха на всю группу.
abstract class MediaControlChannel {
  Stream<IncomingMediaControl> get incoming;

  Future<Result<void, MediaError>> send(
    PeerId peerId,
    MediaControlSignal signal,
  );

  Future<void> close();
}
