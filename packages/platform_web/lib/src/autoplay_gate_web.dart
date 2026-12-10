import 'package:core_domain/core_domain.dart';

/// Web: звук нельзя запустить без жеста пользователя.
///
/// UI вызывает [unlock] на первом тапе. До этого `CallService.join`
/// возвращает `Err(MediaAutoplayBlocked)`.
class WebAutoplayGate implements AutoplayGate {
  bool _unlocked = false;

  @override
  bool get unlocked => _unlocked;

  @override
  Future<Result<void, MediaError>> unlock() async {
    _unlocked = true;
    return const Ok(null);
  }

  @override
  Future<void> close() async {}
}
