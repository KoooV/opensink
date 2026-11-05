import 'dart:convert';

import 'package:core_domain/core_domain.dart';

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
    final key = chatSupersessionKey(event, codec);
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
String? chatSupersessionKey(SyncEvent event, ChatPayloadCodec codec) {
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

/// Удаляет из хранилища superseded-маркеры того же ключа, что и [inserted].
///
/// Победитель — максимум по `(hlc, id)`. Удаляется только проигравший, и только
/// когда победитель уже записан. Сбой записи в реестр не удаляет событие.
/// Сейчас выборка идёт по всей группе (O(n)); индекс по ключу — открытый вопрос.
Future<bool> supersedeChatMarksFor(
  SyncEventStore store,
  SyncEvent inserted,
) async {
  const codec = ChatPayloadCodec();
  final key = chatSupersessionKey(inserted, codec);
  if (key == null) return false;

  final sameKey = <SyncEvent>[];
  for (final record in await store.groupEvents(inserted.groupId)) {
    final decoded = const SyncEventCodec().fromRecord(record);
    if (decoded.isErr) continue;
    final event = decoded.unwrap();
    if (chatSupersessionKey(event, codec) == key) sameKey.add(event);
  }
  if (sameKey.length < 2) return false;

  var winner = sameKey.first;
  for (final event in sameKey.skip(1)) {
    if (event.compareTo(winner) > 0) winner = event;
  }
  var insertedRemoved = false;
  for (final event in sameKey) {
    if (event.id.value == winner.id.value) continue;
    final removed = await store.supersede(
      CompactedMark(
        id: event.id.value,
        groupId: event.groupId,
        channelId: event.channelId,
        author: event.authorId.value,
        physicalMs: event.hlc.physicalMs,
        counter: event.hlc.counter,
      ),
    );
    if (removed && event.id.value == inserted.id.value) insertedRemoved = true;
  }
  return insertedRemoved;
}
