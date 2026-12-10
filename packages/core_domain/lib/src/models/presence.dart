import 'dart:async';

import '../models/identifiers.dart';

enum UserPresenceStatus { online, idle, dnd, offline }

enum EphemeralChatEventKind { typing, presence }

class EphemeralChatEvent {
  const EphemeralChatEvent({
    required this.kind,
    required this.userId,
    required this.expiresAtMs,
    this.channelId,
    this.status,
    this.voiceChannelId,
    this.callId,
    this.muted = false,
    this.deafened = false,
  });

  factory EphemeralChatEvent.typing({
    required UserId userId,
    required ChannelId channelId,
    required int expiresAtMs,
  }) {
    return EphemeralChatEvent(
      kind: EphemeralChatEventKind.typing,
      userId: userId,
      channelId: channelId,
      expiresAtMs: expiresAtMs,
    );
  }

  factory EphemeralChatEvent.presence({
    required UserId userId,
    required UserPresenceStatus status,
    required int expiresAtMs,
    String? voiceChannelId,
    String? callId,
    bool muted = false,
    bool deafened = false,
  }) {
    return EphemeralChatEvent(
      kind: EphemeralChatEventKind.presence,
      userId: userId,
      status: status,
      voiceChannelId: voiceChannelId,
      callId: callId,
      muted: muted,
      deafened: deafened,
      expiresAtMs: expiresAtMs,
    );
  }

  final EphemeralChatEventKind kind;
  final UserId userId;
  final int expiresAtMs;
  final ChannelId? channelId;
  final UserPresenceStatus? status;
  final String? voiceChannelId;

  /// Идентификатор звонка в голосовом канале; `null` вне звонка.
  final String? callId;

  /// Микрофон выключен.
  final bool muted;

  /// Глушится приём (и по правилу D2б микрофон).
  final bool deafened;

  bool isExpired(int nowMs) => nowMs >= expiresAtMs;
}

abstract class EphemeralChatBus {
  Stream<EphemeralChatEvent> get incoming;

  Future<void> publish(EphemeralChatEvent event);

  Future<void> close();
}

class UserPresence {
  const UserPresence({
    required this.userId,
    required this.status,
    required this.expiresAtMs,
    this.voiceChannelId,
    this.callId,
    this.muted = false,
    this.deafened = false,
  });

  final UserId userId;
  final UserPresenceStatus status;
  final String? voiceChannelId;
  final String? callId;
  final bool muted;
  final bool deafened;
  final int expiresAtMs;

  bool isExpired(int nowMs) => nowMs >= expiresAtMs;
}

abstract class PresenceService {
  Map<UserId, UserPresence> get peers;

  Stream<void> get changes;

  Set<UserId> typingIn(ChannelId channelId);

  Future<void> setStatus(UserPresenceStatus status);

  Future<void> setVoiceChannel(ChannelId? channelId);

  /// Состояние голоса: `callId`, `muted`, `deafened`.
  ///
  /// Публикует presence сразу, чтобы mute/deafen видели все участники группы.
  /// [clearCall] сбрасывает `callId` (выход из звонка).
  Future<void> setVoiceState({
    String? callId,
    bool? muted,
    bool? deafened,
    bool clearCall = false,
  });

  Future<void> setTyping(ChannelId channelId, bool typing);

  Future<void> close();
}
