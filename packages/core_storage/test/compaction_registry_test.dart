import 'package:core_domain/core_domain.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

import 'package:core_storage/core_storage.dart';
import 'memory_database.dart';

const String _kAuthor =
    '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

const GroupId _group = GroupId('g1');

EventRecord _record(String id, {int hlc = 100}) => EventRecord(
  id: id,
  groupId: _group,
  channelId: const ChannelId('c1'),
  author: _kAuthor,
  payload: const [1, 2, 3],
  timestamp: hlc,
  signature: 'sig',
);

CompactedMark _mark(String id, {int physicalMs = 100, int counter = 0}) =>
    CompactedMark(
      id: id,
      groupId: _group,
      channelId: const ChannelId('c1'),
      author: _kAuthor,
      physicalMs: physicalMs,
      counter: counter,
    );

void main() {
  group('реестр компакции (core_storage)', () {
    test('AC1: схема v10, таблица compacted_events на чистой установке', () async {
      final db = createMemoryDatabase();
      final store = DriftEventStore(db);
      addTearDown(store.close);

      expect(db.schemaVersion, 10);
      expect(await store.isCompacted('missing'), isFalse);
      expect(await store.compactedEvents(_group), isEmpty);
    });

    test('AC2: DELETE без записи в реестре падает, событие остаётся', () async {
      final executor = NativeDatabase.memory();
      final db = AppDatabase(executor);
      final store = DriftEventStore(db);
      addTearDown(store.close);

      await store.write(_record('e-plain'));

      await expectLater(
        executor.runDelete('DELETE FROM events WHERE id = ?', ['e-plain']),
        throwsA(anything),
      );
      expect(await store.eventById('e-plain'), isNotNull);
    });

    test('AC3: supersede пишет реестр и удаляет событие; неизвестный id — false', () async {
      final db = createMemoryDatabase();
      final store = DriftEventStore(db);
      addTearDown(store.close);

      await store.write(_record('e-old', hlc: 5));

      expect(await store.supersede(_mark('e-unknown')), isFalse);
      expect(await store.isCompacted('e-unknown'), isFalse);

      expect(await store.supersede(_mark('e-old', physicalMs: 5, counter: 7)), isTrue);
      expect(await store.eventById('e-old'), isNull);
      expect(await store.isCompacted('e-old'), isTrue);

      final registry = await store.compactedEvents(_group);
      expect(registry, hasLength(1));
      expect(registry.single.id, 'e-old');
      expect(registry.single.physicalMs, 5);
      expect(registry.single.counter, 7, reason: 'счётчик HLC сохраняется');
    });

    test('AC4: повторная запись компактного id не воскрешает строку', () async {
      final db = createMemoryDatabase();
      final store = DriftEventStore(db);
      addTearDown(store.close);

      await store.write(_record('e-gone'));
      await store.supersede(_mark('e-gone'));

      final again = await store.write(_record('e-gone'));
      expect(again.unwrap().duplicate, isTrue);
      expect(again.unwrap().inserted, isFalse);
      expect(await store.eventById('e-gone'), isNull);
    });

    test('AC1: миграция v9 -> v10 идемпотентна и сохраняет события', () async {
      final executor = NativeDatabase.memory();
      final first = AppDatabase(executor);
      final store = DriftEventStore(first);
      await store.write(_record('e-keep'));

      // Имитация v9: без реестра и с запретом DELETE для всех событий.
      await executor.runCustom('DROP TRIGGER events_delete_only_compacted');
      await executor.runCustom('DROP TABLE compacted_events');
      await executor.runCustom(
        "CREATE TRIGGER events_append_only_no_delete BEFORE DELETE ON events "
        "BEGIN SELECT RAISE(ABORT, 'events are append-only'); END",
      );
      await executor.runUpdate('UPDATE schema_info SET version = 9', []);

      final upgraded = AppDatabase(executor);
      final upgradedStore = DriftEventStore(upgraded);
      expect(await upgradedStore.eventById('e-keep'), isNotNull);
      expect(await upgradedStore.supersede(_mark('e-keep')), isTrue);

      final stored = await executor.runSelect(
        'SELECT version FROM schema_info',
        [],
      );
      expect(stored.single['version'], 10);

      // Повторное открытие на уже мигрированной схеме не падает.
      final again = AppDatabase(executor);
      expect(await DriftEventStore(again).isCompacted('e-keep'), isTrue);
    });
  });
}
