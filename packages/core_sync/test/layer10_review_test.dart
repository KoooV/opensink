import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/ed25519_identity.dart';
import 'support/memory_store.dart';

const _group = GroupId('layer10-review');
const _channel = ChannelId('general');

Future<({Ed25519Identity identity, SyncEngineImpl engine, ChatServiceImpl chat})>
_replica(int index, int Function() nowMs, {EphemeralChatBus? bus}) async {
  final identity = await Ed25519Identity.create(index);
  final engine = SyncEngineImpl(
    store: MemorySyncEventStore(),
    signer: identity.signer,
    localAuthor: identity.author,
    nowMs: nowMs,
  );
  final chat = ChatServiceImpl(
    engine: engine,
    localUser: identity.author,
    bus: bus,
    nowMs: nowMs,
  );
  return (identity: identity, engine: engine, chat: chat);
}

void main() {
  // AC1: упоминания принимаются только от участников группы
  // (send, reply, edit). Вне группы — InvalidMessage.
  test('AC1: упоминания не-участника отклоняются, участника — принимаются',
      () async {
    var now = 1000;
    int clock() => now++;
    final a = await _replica(0, clock);
    final b = await _replica(1, clock);
    final outsider = await Ed25519Identity.create(2);

    await a.engine.createGroup(_group);
    await a.engine.addMember(_group, b.identity.author);

    final sent = (await a.chat.send(_group, _channel, 'base')).unwrap();

    final outsiderSend = await a.chat.send(
      _group,
      _channel,
      'hi',
      mentions: [outsider.author],
    );
    expect(outsiderSend.unwrapErr(), isA<InvalidMessage>());

    final outsiderReply = await a.chat.reply(
      _group,
      _channel,
      sent.id,
      'hi',
      mentions: [outsider.author],
    );
    expect(outsiderReply.unwrapErr(), isA<InvalidMessage>());

    final outsiderEdit = await a.chat.edit(
      _group,
      _channel,
      sent.id,
      'edited',
      mentions: [outsider.author],
    );
    expect(outsiderEdit.unwrapErr(), isA<InvalidMessage>());

    final memberSend = await a.chat.send(
      _group,
      _channel,
      'hi @b',
      mentions: [b.identity.author],
    );
    expect(memberSend.isOk, isTrue);

    final view = await a.chat.view(_group, _channel);
    expect(view.messages, hasLength(2));
    expect(view.messages.last.mentions, [b.identity.author]);

    await a.chat.close();
    await b.chat.close();
  });

  // AC2: typing от пира доходит через общий ephemeral bus и не
  // попадает в лог событий группы.
  test('AC2: typing доставляется пирам через ephemeral bus и не в логе',
      () async {
    var now = 1000;
    int clock() => now;
    final bus = FakeEphemeralChatBus();
    final a = await _replica(0, clock, bus: bus);
    final observerIdentity = await Ed25519Identity.create(1);
    final observer = PresenceServiceImpl(
      bus: bus,
      localUser: observerIdentity.author,
      nowMs: clock,
    );

    await a.engine.createGroup(_group);
    final before = (await a.engine.allEvents(_group)).length;

    await a.chat.setTyping(_group, _channel, true);
    await Future<void>.delayed(Duration.zero);

    expect(observer.typingIn(_channel), contains(a.identity.author));
    expect((await a.engine.allEvents(_group)).length, before);

    now += 10000;
    expect(observer.typingIn(_channel), isEmpty);

    await observer.close();
    await a.chat.close();
    await bus.close();
  });
}
