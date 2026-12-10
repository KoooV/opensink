import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';

/// Presence для тестов: хранит локальное и удалённое состояние голоса.
class TestPresenceService implements PresenceService {
  TestPresenceService({required this.localUser, this.presenceTtl = 90000});

  final UserId localUser;
  final int presenceTtl;
  final Map<UserId, UserPresence> _peers = <UserId, UserPresence>{};
  final List<EphemeralChatEvent> published = <EphemeralChatEvent>[];
  final StreamController<void> _changes = StreamController<void>.broadcast();

  UserPresenceStatus _status = UserPresenceStatus.online;
  ChannelId? _voice;
  String? _callId;
  bool _muted = false;
  bool _deafened = false;

  ChannelId? get localVoiceChannel => _voice;
  String? get localCallId => _callId;
  bool get localMuted => _muted;
  bool get localDeafened => _deafened;

  void see(
    UserId user, {
    ChannelId? voiceChannelId,
    String? callId,
    bool muted = false,
    bool deafened = false,
  }) {
    _peers[user] = UserPresence(
      userId: user,
      status: UserPresenceStatus.online,
      voiceChannelId: voiceChannelId?.value,
      callId: callId,
      muted: muted,
      deafened: deafened,
      expiresAtMs: 1 << 31,
    );
    if (!_changes.isClosed) _changes.add(null);
  }

  void leave(UserId user) {
    _peers.remove(user);
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Map<UserId, UserPresence> get peers =>
      Map<UserId, UserPresence>.unmodifiable(_peers);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Set<UserId> typingIn(ChannelId channelId) => const <UserId>{};

  @override
  Future<void> setStatus(UserPresenceStatus status) async {
    _status = status;
    published.add(_event());
  }

  @override
  Future<void> setVoiceChannel(ChannelId? channelId) async {
    _voice = channelId;
    published.add(_event());
  }

  @override
  Future<void> setVoiceState({
    String? callId,
    bool? muted,
    bool? deafened,
    bool clearCall = false,
  }) async {
    if (clearCall) {
      _callId = null;
    } else if (callId != null) {
      _callId = callId;
    }
    if (muted != null) _muted = muted;
    if (deafened != null) _deafened = deafened;
    if (_deafened) _muted = true;
    published.add(_event());
  }

  EphemeralChatEvent _event() => EphemeralChatEvent.presence(
    userId: localUser,
    status: _status,
    voiceChannelId: _voice?.value,
    callId: _callId,
    muted: _muted,
    deafened: _deafened,
    expiresAtMs: (1 << 31) + presenceTtl,
  );

  @override
  Future<void> setTyping(ChannelId channelId, bool typing) async {}

  @override
  Future<void> close() async {
    if (!_changes.isClosed) await _changes.close();
  }
}

/// Детерминированный PeerId по идентификатору пользователя.
PeerId peerOf(UserId user) => PeerId(
  Uint8List.fromList(utf8.encode(user.value).take(32).toList()),
);
