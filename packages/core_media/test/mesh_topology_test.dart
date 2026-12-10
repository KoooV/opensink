import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_media/core_media.dart';
import 'package:test/test.dart';

PeerId peer(int seed) => PeerId(Uint8List.fromList(<int>[seed]));

void main() {
  group('MeshTopology', () {
    test('план mesh в детерминированном порядке', () async {
      final topology = MeshTopology();
      final result = topology.plan(
        {peer(3), peer(1), peer(2)},
        const <PeerId, PeerCapabilities>{},
      );
      expect(result.isOk, isTrue);
      final plan = result.unwrap();
      expect(plan.type, TopologyType.mesh);
      expect(plan.participants.map((p) => p.publicKey.first), <int>[1, 2, 3]);
      await topology.close();
    });

    test('лимит 6: седьмой участник — Result-отказ', () {
      final topology = MeshTopology();
      final result = topology.plan(
        {for (var i = 1; i <= 7; i++) peer(i)},
        const <PeerId, PeerCapabilities>{},
      );
      expect(result.isErr, isTrue);
      expect(result.unwrapErr(), isA<MediaTopologyCapacityExceeded>());
    });

    test('audio=false пир не входит в план', () {
      final topology = MeshTopology();
      final withoutAudio = peer(9);
      final result = topology.plan(
        {peer(1), withoutAudio},
        <PeerId, PeerCapabilities>{
          withoutAudio: const PeerCapabilities(audio: false),
        },
      );
      expect(result.unwrap().participants, <PeerId>{peer(1)});
    });

    test('close идемпотентен, после close — отказ', () async {
      final topology = MeshTopology();
      await topology.close();
      await topology.close();
      final result = topology.plan({peer(1)}, const <PeerId, PeerCapabilities>{});
      expect(result.isErr, isTrue);
    });
  });
}
