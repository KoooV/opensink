import 'package:meta/meta.dart';

import '../result.dart';
import 'media.dart';

/// Аудио-маршрут вывода. Поддерживается только Android.
enum AudioRoute { speaker, earpiece, bluetooth, headset }

@immutable
class AudioDevice {
  const AudioDevice({
    required this.id,
    required this.label,
    required this.isInput,
    required this.isOutput,
    this.isDefault = false,
  });

  final String id;
  final String label;
  final bool isInput;
  final bool isOutput;
  final bool isDefault;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AudioDevice &&
          id == other.id &&
          label == other.label &&
          isInput == other.isInput &&
          isOutput == other.isOutput &&
          isDefault == other.isDefault;

  @override
  int get hashCode => Object.hash(id, label, isInput, isOutput, isDefault);

  @override
  String toString() => 'AudioDevice($id, input=$isInput, output=$isOutput)';
}

/// Выбор устройств ввода/вывода и маршрута.
///
/// Недоступная возможность — явный `Err(MediaNotSupported)`, не тихий no-op.
abstract class AudioDevices {
  Future<List<AudioDevice>> list();

  Future<Result<void, MediaError>> selectInput(String deviceId);

  Future<Result<void, MediaError>> selectOutput(String deviceId);

  Future<Result<void, MediaError>> selectRoute(AudioRoute route);

  /// Hot-plug: список устройств изменился.
  Stream<List<AudioDevice>> get changes;

  Stream<AudioRoute> get routeChanges;

  Future<void> close();
}
