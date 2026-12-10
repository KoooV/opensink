import 'package:core_domain/core_domain.dart';

/// Mesh-топология: каждый слышит каждого, лимит участников.
class MeshTopology implements MediaTopology {
  MeshTopology({this.limit = 6});

  final int limit;
  bool _closed = false;

  @override
  Result<TopologyPlan, MediaTopologyError> plan(
    Set<PeerId> participants,
    Map<PeerId, PeerCapabilities> capabilities, {
    int? maxParticipants,
  }) {
    final cap = maxParticipants ?? limit;
    if (_closed) {
      return const Err(MediaTopologyUnsupported('closed'));
    }
    final audible = participants
        .where((peer) => capabilities[peer]?.audio ?? true)
        .toList(growable: false);
    if (audible.length > cap) {
      return Err(MediaTopologyCapacityExceeded(cap));
    }
    // Детерминированный порядок: по открытому ключу PeerId.
    audible.sort((a, b) => _compare(a, b));
    return Ok(
      TopologyPlan(
        type: TopologyType.mesh,
        participants: Set<PeerId>.unmodifiable(audible),
      ),
    );
  }

  static int _compare(PeerId a, PeerId b) {
    final left = a.publicKey;
    final right = b.publicKey;
    final length = left.length < right.length ? left.length : right.length;
    for (var i = 0; i < length; i++) {
      final diff = left[i] - right[i];
      if (diff != 0) return diff;
    }
    return left.length - right.length;
  }

  @override
  Future<void> close() async => _closed = true;
}
