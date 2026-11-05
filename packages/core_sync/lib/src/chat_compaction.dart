import 'dart:convert';

import 'chat_codec.dart';
import 'sync_event.dart';

/// Компакция маркеров прочтения и реакций.
///
/// Для каждого ключа, который проекция `ChatProjection` реально учитывает, оставляется
/// максимальное по `(hlc, id)` событие; остальные отбрасываются. Проекция
/// читает эти ключи по принципу последней записи, поэтому результат совпадает
/// с проекцией полного набора. Остальные события (сообщения, правки, удаления,
/// групповые события и нечитаемые payload) сохраняются без изменений.
List<SyncEvent> compactChatMarks(Iterable<SyncEvent> events) {
  const codec = ChatPayloadCodec();
  final byId = <String, SyncEvent>{};
  final latest = <String, SyncEvent>{};

  for (final event in events) {
    final key = _supersessionKey(event, codec);
    if (key == null) {
      byId[event.id.value] = event;
      continue;
    }
    final current = latest[key];
    if (current == null || current.compareTo(event) < 0) {
      latest[key] = event;
    }
  }

  for (final event in latest.values) {
    byId[event.id.value] = event;
  }
  return byId.values.toList()..sort((a, b) => a.compareTo(b));
}

/// Ключ, внутри которого действует правило «последнее побеждает».
/// `null` — событие не участвует в компакции.
String? _supersessionKey(SyncEvent event, ChatPayloadCodec codec) {
  switch (event.kind) {
    case SyncEventKind.readMarked:
      final channel = event.channelId;
      final target = event.targetId;
      if (channel == null || target == null || target.isEmpty) return null;
      return jsonEncode([
        'read',
        event.groupId.value,
        channel.value,
        event.authorId.value,
      ]);
    case SyncEventKind.messageReactionSet:
      final target = event.targetId;
      if (target == null) return null;
      final payload = codec.decodeReaction(event.payload);
      if (payload == null || payload.emoji.isEmpty) return null;
      return jsonEncode([
        'reaction',
        event.groupId.value,
        target,
        payload.emoji,
        event.authorId.value,
      ]);
    default:
      return null;
  }
}
