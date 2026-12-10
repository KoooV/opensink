import '../result.dart';
import 'media.dart';

/// Web: звук запускается только после жеста пользователя.
///
/// UI вызывает [unlock] на первом тапе; без этого звонок возвращает
/// `Err(MediaAutoplayBlocked)`.
abstract class AutoplayGate {
  bool get unlocked;

  Future<Result<void, MediaError>> unlock();

  Future<void> close();
}
