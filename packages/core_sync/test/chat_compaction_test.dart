import 'dart:math';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/test_signer.dart';

const _group = GroupId('g');
const _channel = ChannelId('c');
const _codec = ChatPayloadCodec();

Future<SyncEvent> _message(int author, int hlc, String text) async {
  return signedEvent(
    signer: TestSigner(testAuthor(author).value),
    author: testAuthor(author),
    groupId: _group,
    channelId: _channel,
    hlc: Hlc(hlc, 0),
    kind: SyncEventKind.messageCreated,
    payload: _codec.encode(ChatPayload(text: text)),
  );
}

Future<SyncEvent> _reaction(
  int author,
  int hlc,
  String messageId,
  String emoji, {
  required bool active,
}) async {
  return signedEvent(
    signer: TestSigner(testAuthor(author).value),
    author: testAuthor(author),
    groupId: _group,
    channelId: _channel,
    hlc: Hlc(hlc, 0),
    kind: SyncEventKind.messageReactionSet,
    targetId: messageId,
    payload: _codec.encodeReaction(
      ReactionPayload(emoji: emoji, active: active),
    ),
  );
}

Future<SyncEvent> _readMark(int author, int hlc, String messageId) async {
  return signedEvent(
    signer: TestSigner(testAuthor(author).value),
    author: testAuthor(author),
    groupId: _group,
    channelId: _channel,
    hlc: Hlc(hlc, 0),
    kind: SyncEventKind.readMarked,
    targetId: messageId,
  );
}

/// Наблюдаемое состояние проекции: реакции по сообщениям и маркеры прочтения.
Map<String, Object> _snapshot(Iterable<SyncEvent> events) {
  final projection = ChatProjection.fromEvents(events);
  return {
    'messages': {
      for (final m in projection.messages.values)
        m.id: {
          for (final entry in m.reactions.entries)
            entry.key: (entry.value.toList()..sort()),
        },
    },
    'marks': {
      for (final entry in projection.readMarkers.entries)
        entry.key: '${entry.value.messageId}@${entry.value.hlcMs}',
    },
  };
}

Set<String> _ids(Iterable<SyncEvent> events) => {
  for (final e in events) e.id.value,
};

/// Случайный сценарий: сообщения, реакции-переключатели и маркеры прочтения
/// от нескольких авторов с совпадающими и перемешанными HLC.
Future<List<SyncEvent>> _scenario(int seed) async {
  final rnd = Random(seed);
  final events = <SyncEvent>[];
  final messageIds = <String>[];
  for (var i = 0; i < 6; i++) {
    final created = await _message(rnd.nextInt(4), 1 + rnd.nextInt(50), 'm$i');
    events.add(created);
    messageIds.add(created.id.value);
  }
  const emojis = ['x', 'y'];
  for (var i = 0; i < 120; i++) {
    events.add(
      await _reaction(
        rnd.nextInt(4),
        1 + rnd.nextInt(100),
        messageIds[rnd.nextInt(messageIds.length)],
        emojis[rnd.nextInt(emojis.length)],
        active: rnd.nextBool(),
      ),
    );
  }
  for (var i = 0; i < 60; i++) {
    events.add(
      await _readMark(
        rnd.nextInt(4),
        1 + rnd.nextInt(100),
        messageIds[rnd.nextInt(messageIds.length)],
      ),
    );
  }
  return events;
}

void main() {
  group('compactChatMarks / сохранение проекции', () {
    test('AC1: проекция после компакции совпадает с исходной', () async {
      for (var seed = 0; seed < 20; seed++) {
        final events = await _scenario(seed);
        final shuffled = [...events]..shuffle(Random(seed + 1000));
        final compacted = compactChatMarks(shuffled);
        expect(
          _snapshot(compacted),
          equals(_snapshot(events)),
          reason: 'seed=$seed',
        );
      }
    });

    test('AC4: нечитаемый payload реакции не удаляется', () async {
      final msg = await _message(0, 1, 'hi');
      final broken = await signedEvent(
        signer: TestSigner(testAuthor(1).value),
        author: testAuthor(1),
        groupId: _group,
        channelId: _channel,
        hlc: const Hlc(5, 0),
        kind: SyncEventKind.messageReactionSet,
        targetId: msg.id.value,
        payload: Uint8List.fromList([0xff, 0xff, 0xff]),
      );
      final kept = _ids(compactChatMarks([msg, broken]));
      expect(kept, containsAll([msg.id.value, broken.id.value]));
    });
  });

  group('compactChatMarks / правило хранения', () {
    test('AC2: для каждого ключа остаётся максимальное событие', () async {
      final msg = await _message(0, 1, 'hi');
      final mid = msg.id.value;
      final r1 = await _reaction(1, 1, mid, 'x', active: true);
      final r2 = await _reaction(1, 2, mid, 'x', active: true);
      final r3 = await _reaction(1, 3, mid, 'x', active: false);
      final otherEmoji = await _reaction(1, 1, mid, 'y', active: true);
      final m5 = await _readMark(1, 5, mid);
      final m9 = await _readMark(1, 9, mid);
      final mOther = await _readMark(2, 4, mid);

      final kept = _ids(
        compactChatMarks([msg, r1, r2, r3, otherEmoji, m5, m9, mOther]),
      );

      expect(kept, contains(msg.id.value), reason: 'сообщения не трогаем');
      expect(kept, contains(r3.id.value));
      expect(kept, isNot(contains(r1.id.value)));
      expect(kept, isNot(contains(r2.id.value)));
      expect(kept, contains(otherEmoji.id.value), reason: 'другой ключ');
      expect(kept, contains(m9.id.value));
      expect(kept, isNot(contains(m5.id.value)));
      expect(kept, contains(mOther.id.value), reason: 'другой автор');
    });

    test('AC3: идемпотентна и не зависит от порядка входа', () async {
      final events = await _scenario(42);
      final once = compactChatMarks(events);
      final twice = compactChatMarks(once);
      expect(_ids(twice), equals(_ids(once)));

      final reversed = compactChatMarks(events.reversed);
      expect(_ids(reversed), equals(_ids(once)));
    });

    test('AC5: замер — размер журнала ограничен числом ключей', () async {
      final rnd = Random(1);
      final messageIds = <String>[];
      final events = <SyncEvent>[];
      for (var i = 0; i < 20; i++) {
        final created = await _message(0, 1, 'm$i');
        events.add(created);
        messageIds.add(created.id.value);
      }
      const emojis = ['x', 'y', 'z'];
      final reactionKeys = <String>{};
      final markKeys = <String>{};
      for (var i = 0; i < 2000; i++) {
        final author = rnd.nextInt(50);
        final mid = messageIds[rnd.nextInt(messageIds.length)];
        final emoji = emojis[rnd.nextInt(emojis.length)];
        reactionKeys.add('$mid|$emoji|$author');
        events.add(
          await _reaction(author, 2 + i, mid, emoji, active: rnd.nextBool()),
        );
      }
      for (var i = 0; i < 2000; i++) {
        final author = rnd.nextInt(50);
        final mid = messageIds[rnd.nextInt(messageIds.length)];
        markKeys.add('$author');
        events.add(await _readMark(author, 3000 + i, mid));
      }

      final kept = compactChatMarks(events);
      final keptReactions = kept
          .where((e) => e.kind == SyncEventKind.messageReactionSet)
          .length;
      final keptMarks = kept
          .where((e) => e.kind == SyncEventKind.readMarked)
          .length;
      // ignore: avoid_print
      print(
        'compaction: total=${events.length} kept=${kept.length} '
        'reactions 2000->$keptReactions '
        '(keys=${reactionKeys.length}), marks 2000->$keptMarks '
        '(keys=${markKeys.length})',
      );

      expect(keptReactions, reactionKeys.length);
      expect(keptMarks, markKeys.length);
      expect(kept.length, lessThan(events.length ~/ 2));
    });
  });

  group('ингресс: порог по автору (guard)', () {
    test('AC6: легитимный всплеск проходит, спам отсекается', () async {
      final author = testAuthor(0);
      final signer = TestSigner(author.value);
      final store = MemorySyncEventStore();
      var now = 1000;
      final pipeline = SyncIngestPipeline(
        store: store,
        signer: signer,
        membershipCheck: (_) => MembershipStatus.member,
        nowMs: () => now,
      );

      // 50 сообщений: по одной реакции и одному маркеру на каждое = 100 событий.
      for (var i = 0; i < 100; i++) {
        final event = await signedEvent(
          signer: signer,
          author: author,
          groupId: _group,
          channelId: _channel,
          hlc: Hlc(now + i, 0),
          kind: i.isEven
              ? SyncEventKind.messageReactionSet
              : SyncEventKind.readMarked,
          targetId: 'm${i ~/ 2}',
          payload: i.isEven
              ? _codec.encodeReaction(
                  const ReactionPayload(emoji: 'x', active: true),
                )
              : null,
        );
        expect((await pipeline.ingest(event)).isOk, isTrue, reason: 'i=$i');
      }

      var rejected = 0;
      for (var i = 100; i < 400; i++) {
        final event = await signedEvent(
          signer: signer,
          author: author,
          groupId: _group,
          channelId: _channel,
          hlc: Hlc(now + i, 0),
          kind: SyncEventKind.readMarked,
          targetId: 'm$i',
        );
        final result = await pipeline.ingest(event);
        if (result.isErr && result.unwrapErr() is AuthorRateLimited) {
          rejected++;
        }
      }
      expect(rejected, 300 - (240 - 100));
    });
  });
}
