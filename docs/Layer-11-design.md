# Layer-11: аудио-звонки (design doc)

Черновик для согласования. Код не написан. Все спорные места вынесены в
`§13` и помечены `D1…D9`.

## 1. Границы

Входит:

- `core_media`: `CallService`, `MeshTopology`, аудио-профиль, детектор
  говорящего, адаптация битрейта, наблюдение за восстановлением.
- расширение портов в `core_domain` (медиа-сессия одного пира, аудиоустройства,
  разблокировка автовоспроизведения) + in-memory fakes;
- расширение `core_peer`: треки в **существующем** `RTCPeerConnection`
  (renegotiation), параметры отправителя, метрики RTP;
- минимальный platform-слой: выбор устройств, маршрут, autoplay;
- DI-провайдеры в `apps/app` вместо `FakeMediaTopology`.

Не входит (отдельные слои):

- hosted-топология, выборы лидера, `LeaderLease` — Layer-13;
- демонстрация экрана, `ScreenCaptureSource` — Layer-12;
- foreground service, разрешения, «звонок переживает сворачивание» — Layer-14;
- UI (панель звонка, плитки, кнопки) — Layer-16; здесь только провайдеры и
  модель состояния для будущего UI;
- видео в звонке. Только аудио, как в задаче Layer-11.

## 2. На что опираемся (факты из репозитория)

| Что | Где | Состояние |
|-----|-----|-----------|
| `core_media` | `packages/core_media/lib/core_media.dart` | пустой stub, зависимость только `core_domain` |
| `MediaTopology` / `TopologyPlan` / `PeerCapabilities` | `core_domain/lib/src/interfaces/media_topology.dart` | есть, `plan()` синхронный, без типа ошибки |
| `PeerLink` | `core_domain/lib/src/interfaces/peer_link.dart` | `send/incoming/state/stats/close`; **медиа-API нет** |
| `Transport` | `core_domain/lib/src/interfaces/transport.dart` | `connect/events/send/relayIncoming/statsFor/close` |
| `RtcPeerConnection` | `core_peer/lib/src/rtc/rtc_types.dart` | offer/answer/ICE/renegotiation/data channel/getStats; **`addTrack` нет** |
| perfect negotiation | `core_peer/lib/src/peer_link.dart` | `_scheduleNegotiation`, `_needsNegotiation`, glare по polite/impolite и счётчику сессии, `onRenegotiationNeeded` уже подключён (`peer_link.dart:269`) |
| сигналы линка | `core_peer/lib/src/signaling/peer_signal.dart` | JSON `offer/answer/ice/hangup` + `session` + `reset`, `maxSignalBytes = 128 KiB` |
| `CallControl` | `core_protocol/lib/src/messages.dart:1185` | тип есть, используется только в тесте кодека |
| presence | `core_domain/lib/src/models/presence.dart` | `voiceChannelId` есть; `muted`/`deafened`/`callId` нет; TTL 90 с, heartbeat нет (`OPEN_QUESTIONS`, блокер) |
| `PresenceServiceImpl` | `core_sync/lib/src/presence_service_impl.dart` | `setVoiceChannel`, TTL, `close()` шлёт `offline` |
| лимит линков | `PeerConnectionConfig.maxConcurrentLinks` | 16 |
| каналы | `core_domain/lib/src/models/channel.dart` | `type: 'text' \| 'voice'` |

Отсюда два главных вывода:

1. Renegotiation-механика уже написана. Медиа не должна создавать второй
   `RTCPeerConnection` и не должна писать свой negotiation. Нужно только добавить
   треки и метрики в обёртку `RtcPeerConnection`.
2. `CallControl` для медиа-SDP не подходит: renegotiation идёт по `PeerSignal`
   (там `session`/`reset` и защита от glare). Использовать `CallControl` —
   значит завести второй путь сигнализации к тому же `PeerLink`.

## 3. Итоговая схема

```
CallService (core_media, pure Dart)
  ├─ PresenceService      (core_domain)  — join/leave/mute/deafen, voiceChannelId
  ├─ EphemeralChatBus     (core_domain)  — транспорт presence (не лог)
  ├─ MeshTopology         (core_media)   — лимит N, отказ
  ├─ MediaSessions        (core_domain, новый порт) — трек на каждого пира
  ├─ AudioDevices         (core_domain, новый порт) — вход/выход/маршрут
  └─ CallConfig/clock     — интервалы, пороги, N

MediaSessions реализация (core_peer):
  Transport.linkFor(PeerId) → WebRtcPeerLink → media-секция того же PC
  RtcPeerConnection.addTrack / sender.setParameters / getStats
```

`core_media` остаётся чистым Dart: никаких `MediaStream`, `RTCPeerConnection`,
`dart:io`, flutter. Треки передаются как непрозрачные дескрипторы.

## 4. Порты в `core_domain` (предлагаемые)

Новые файлы, каждый с fake в `fakes.dart`/`chat_fakes.dart`:

### 4.1 `media_session.dart`

```dart
enum MediaTrackKind { audio }

/// Локальный источник: микрофон. Создаёт platform-слой, ядро его не открывает.
abstract class AudioSource {
  String get id;              // стабильный id устройства/источника
  Future<void> close();
}

/// Непрозрачный удалённый трек: ядро не трогает его содержимое.
abstract class RemoteAudioTrack {
  String get id;
  String get peerId;          // чей трек
  Future<void> setVolume(double level); // 0..1, для будущего per-peer volume
}

/// Медиа-сессия с одним пиром поверх уже существующего PeerLink.
abstract class MediaSession {
  PeerId get peerId;
  Stream<RemoteAudioTrack> get remoteTracks;
  Stream<MediaSessionState> get states;

  Future<Result<void, MediaError>> publishMicrophone(AudioSource source);
  Future<Result<void, MediaError>> stopMicrophone();

  /// Профиль кодека и потолок битрейта для этого пира.
  Future<Result<void, MediaError>> applyProfile(AudioProfile profile);

  /// Снимок RTP-метрик этого пира.
  Future<MediaStats?> stats();

  Future<void> close();
}

abstract class MediaSessions {
  /// null — у пира нет прямого линка (только relay).
  MediaSession? sessionFor(PeerId peerId);
  Future<Result<MediaSession, MediaError>> open(PeerId peerId);
  Future<void> close();
}
```

`MediaSession`/`MediaSessions` — единственная точка, где `core_media` касается
WebRTC. Всё остальное — состояние и политика.

### 4.2 `audio_devices.dart`

```dart
class AudioDevice { final String id, label; final bool isInput, isOutput, isDefault; }

abstract class AudioDevices {
  Future<List<AudioDevice>> list();
  Future<Result<void, MediaError>> selectInput(String deviceId);
  Future<Result<void, MediaError>> selectOutput(String deviceId);
  /// Android: speaker/earpiece/bluetooth/headset. Остальные: no-op + Err(Unsupported).
  Future<Result<void, MediaError>> selectRoute(AudioRoute route);
  Stream<List<AudioDevice>> get changes; // hot-plug
  Stream<AudioRoute> get routeChanges;
}
```

### 4.3 `autoplay.dart`

```dart
/// Web: звук нельзя запустить без жеста. UI вызывает unlock() на первом тапе.
abstract class AutoplayGate {
  bool get unlocked;
  Future<Result<void, MediaError>> unlock();
}
```

### 4.4 ошибки

`sealed class MediaError` (`core_domain`): `MediaNotSupported`, `MediaNoDirectLink`,
`MediaCapacityExceeded(limit)`, `MediaDeviceUnavailable`, `MediaAutoplayBlocked`,
`MediaNegotiationFailed`, `MediaClosed`. `toString()` без секретов, без SDP.

### 4.5 изменение `MediaTopology` (D1)

Сейчас `TopologyPlan plan(...)` не умеет отказывать. Варианты:

- **A (рекомендую)**: `Result<TopologyPlan, MediaTopologyError> plan(...)`.
  Правим `FakeMediaTopology` и `apps/app` (1 место). Отказ типизирован.
- B: оставить `plan()`, а отказ делает `CallService.join` по числу участников.
  Меньше правок, но лимит дублируется в двух местах и `plan` врёт.

## 5. Присутствие и «не через лог» (D2)

Задача требует: join/leave/mute/deafen — через control-канал и presence.
Предлагаемое разделение:

| Сигнал | Куда | Почему |
|--------|------|--------|
| join / leave | `EphemeralChatEvent.presence` c `voiceChannelId` | видно всем участникам группы, не только звонящим |
| muted / deafened / callId | те же presence-события, новые поля | иконка «muted» у всех, TTL продлевается |
| «говорит» | локально из `getStats` | 10–20 Гц на пир — дорого для presence |
| просьба перезапустить трек, смена профиля | `control` data channel, новый `MediaControl` | адресно пиру, без эха на всю группу |

Изменения модели (обратная совместимость через nullable):

```dart
EphemeralChatEvent({
  existing fields,
  String? callId,
  bool muted = false,
  bool deafened = false,
})
```

Плюс `UserPresence` получает `callId`, `muted`, `deafened` (копируются из
события). `PresenceServiceImpl._apply` расширяется, `_publishPresence` берёт
их из локального состояния.

**Heartbeat (D2а).** `OPEN_QUESTIONS` фиксирует: presence пропадает через 90 с,
heartbeat нет. `CallService` во время звонка публикует presence каждые
`presenceTtl/2` (45 с) и сразу при изменении mute/deafen. Это закрывает и
«пропадание», и «участник висит в канале после падения». Вне звонка heartbeat
не добавляем — это отдельное решение по `PresenceService`.

**Deafen = mute.** Discord-семантика: deafen глушит и приём, и микрофон.
Фиксируем явно: `setDeafened(true)` ставит `muted = true`; `setDeafened(false)`
микрофон не возвращает. Отказ от этого — D2б.

**Лимит.** `CallConfig.maxParticipants = 6` (по умолчанию). Проверка при
`join`: число уже вошедших (по presence) + 1 > N → `Err(MediaCapacityExceeded)`.
Дополнительно `MeshTopology.plan` режет набор до N (защита от расхождения
presence).

## 6. `CallService` (core_media)

Pure Dart, без таймеров-скрытых: часы и интервалы инъектируются.

```dart
class CallConfig {
  final int maxParticipants;        // 6
  final Duration presenceRefresh;   // 45 s, = presenceTtl/2
  final Duration speakingRelease;   // 300 ms
  final Duration audioStallTimeout; // 3 s
  final Duration mediaRecoverTimeout; // 10 s
  final AudioProfilePolicy profilePolicy;
}

class CallService {
  CallService({required PresenceService presence, required MediaSessions media,
               required MediaTopology topology, required AudioDevices devices,
               required UserId localUser, required CallConfig config,
               int Function()? nowMs});

  CallState get state;              // sealed
  Stream<CallState> get states;
  Map<UserId, ParticipantAudio> get participants; // muted/deafened/speaking/level
  Result<void, MediaError> get lastError;

  Future<Result<void, MediaError>> join(ChannelId channelId);
  Future<void> leave();
  Future<void> setMuted(bool muted);
  Future<void> setDeafened(bool deafened);
  Future<void> close();
}
```

`CallState` (sealed): `CallIdle`, `CallJoining(channelId)`, `CallActive(channelId,
callId, participants, muted, deafened)`, `CallReconnecting(channelId, peerIds,
sinceMs)`, `CallLeft(reason)`.

Порядок `join`:

1. состояние `idle`, иначе `Err(MediaStateError)`;
2. канал существует и `type == 'voice'` (нужен `IGroupState`; D3);
3. members и presence не дают лимит превышен → отказ;
4. `mesh.plan(...)` → `MeshTopology` даёт состав;
5. `MediaSessions.open(peer)` для каждого прямого пира; у кого `null` —
   `MediaNoDirectLink`, пир в звонке не слышен, в UI «нет прямого канала»;
6. `publishMicrophone`, профиль по числу участников;
7. `presence.setVoiceChannel(channel)` + первый presence-пакет с `callId`;
8. `CallActive`, старт heartbeat.

`leave`: закрыть сессии, `presence.setVoiceChannel(null)`, `CallLeft`.
Никакой записи в `EventStore`, ни одного подписанного события — проверяется
тестом.

## 7. `MeshTopology` (core_media)

- `plan()` всегда `mesh`, `participants = {локальный} ∪ прямые пиры`, отсечение
  до `maxParticipants` (детерминированно: по `PeerId`, локальный всегда внутри).
- `PeerCapabilities.audio == false` → пир не в плане, в UI отдельная строка.
- `screen` не используется (Layer-12).
- `close()` идемпотентный.
- Hosted не реализуем; если в будущем `TopologyType.hosted` придёт извне —
  `MeshTopology` его не создаёт.

## 8. `core_peer`: треки в существующем соединении

Расширение `rtc_types.dart` (D4):

```dart
class RtcAudioTrackOptions {
  final bool echoCancellation, noiseSuppression, autoGainControl;
  final String? deviceId;
}

abstract interface class RtcAudioSender {
  Future<void> setMaxBitrate(int bitsPerSecond);
  Future<void> setDtx(bool enabled);
}

abstract interface class RtcPeerConnection {
  // + к существующему
  Future<RtcAudioSender> addMicrophone(RtcAudioTrackOptions options);
  Future<void> removeMicrophone();
  Stream<RtcRemoteAudio> get remoteAudio;
  Map<String, Object?>? get audioParameters; // текущие параметры отправителя
}

class RtcRemoteAudio { final String trackId, streamId; }
```

Реализация в `flutter_rtc.dart`: `navigator.mediaDevices.getUserMedia({'audio':
{...}})`, `pc.addTrack(track, stream)`, `pc.onTrack`, `sender.setParameters`.
Имена конкретных методов flutter_webrtc 1.6.2 (`getUserMedia`, `MediaStream`,
`RTCRtpSender.setParameters`, `Helper.switchAudioOutput`,
`Helper.setSpeakerphoneOn`) **надо прочитать в `~/.pub-cache` до кода** — это
правило AGENTS, здесь намеренно не утверждаю их поведение.

Renegotiation: `addTrack` вызывает `onRenegotiationNeeded`, который уже ведёт
`_scheduleNegotiation()`. `_shouldOffer`/`_needsNegotiation` в `peer_link.dart`
уже умеют отложить offer до стабильного состояния. Требуется проверка (S0):
повторный offer на уже подключённом PC не ломает data channels и проходит при
glare. Если ломает — правка только в `peer_link.dart`, без нового пути
сигнализации.

`WebRtcPeerLink` получает `MediaSession` (реализация `PeerMediaSession`),
`WebRtcTransport.mediaFor(peerId)` → `linkFor(peerId)?.media`. В `core_domain`
`PeerLink` не меняем: медиа живёт в отдельном порте, `Transport` не знает о
треках.

## 9. Профиль звука и битрейт

Общие настройки всех отправителей: Opus, mono, 48 кГц, `ptime` 20 мс, DTX вкл,
in-band FEC вкл, `echoCancellation/noiseSuppression/autoGainControl` вкл
(отключаемы настройкой устройства).

| Участников | Битрейт на пира | Обоснование |
|-----------:|----------------:|-------------|
| 2 | 32 кбит/с | один собеседник, запас на музыку/голос |
| 3–4 | 28 кбит/с | 3–4 потока, аплинк ~100 кбит/с |
| 5–6 | 24 кбит/с | 5–6 потоков, аплинк ~150 кбит/с |

Константы в `AudioProfilePolicy`; значения стартовые, меняются после замера
(«не заявлять выигрыш без замера»).

Адаптация по каждому линку отдельно, по `MediaStats.loss` (реальные RTP-потери;
`PeerLinkStats.loss` для data channel всегда 0 — см. комментарий в
`peer_link.dart`):

| Потери за окно 5 с | Действие |
|--------------------|----------|
| < 3 % | целевой битрейт |
| 3–8 % | ×0.75, FEC остаётся |
| 8–15 % | ×0.5 + DTX |
| > 15 % | 16 кбит/с, только DTX; если 2 окна подряд — «плохое соединение» в UI |

Гистерезис: минимум 2 окна, шаг не чаще 10 с, повышение — только после 3
чистых окон. Изменение — `RtcAudioSender.setMaxBitrate`.

## 10. Индикатор говорящего

- Источник: `getStats()` → `inbound-rtp` (`kind == audio`) поле `audioLevel`
  (0..1) для каждого удалённого пира; локально — `media-source`/`outbound-rtp`.
- Порог 0.02 (≈ −34 dBFS); атака 100 мс, спад 300 мс; сглаживание EMA α=0.3.
- Наружу: `ParticipantAudio.speaking` + `level` (0..1) через `Stream<CallState>`
  и `participants`. Никакого presence-трафика.
- mute пира берётся из presence, не из уровня: заглушённый микрофон даёт тишину,
  но статус известен заранее.

## 11. Устройства, маршрут, autoplay

| Платформа | Вход/выход | Маршрут | Autoplay |
|-----------|------------|---------|----------|
| Linux | выбор входа/выхода через flutter_webrtc, проверка PipeWire/PulseAudio | нет (только системный) | нет |
| Android | `RECORD_AUDIO` (разрешение — Layer-14), выбор устройств | speaker/earpiece/bluetooth/headset + audio focus (Layer-14) | нет |
| Web | выбор устройств браузерным API | нет | `AutoplayGate.unlock()` на первом жесте, иначе `MediaAutoplayBlocked` и кнопка «Включить звук» |

Конкретные вызовы `flutter_webrtc` (1.6.2) для каждого пункта — `TODO(verify)`
по исходникам в `~/.pub-cache`; в дизайне не фиксирую имена, чтобы не выдумать
API. Если маршрут/смена устройства в библиотеке недоступны — реализация
`Err(MediaDeviceUnavailable)` + запись в `OPEN_QUESTIONS`, а не молчаливый no-op.

## 12. Сеть: обрыв и восстановление (без повторного входа)

1. `PeerLinkState.disconnected` → `CallReconnecting`; ICE restart делает
   `peer_link.dart` сам (`restartIce`), `core_media` его не дублирует.
2. Если после `connected` нет входящего RTP 3 с → `MediaControl(trackRestart)`
   по `control`-каналу тому же пиру (новый message type, D5).
3. Пир по просьбе делает    `removeMicrophone` + `addMicrophone` и повторное согласование; при неудаче → `Err(MediaNegotiationFailed)` для этого пира,
   остальные продолжают.
4. 10 с без звука → пир помечается «звук недоступен», звонок не закрывается.
5. `PeerLinkState.failed` → тот же путь; сессия удаляется после `connect`
   пересоздания линка (транспорт пересоздаёт ссылку сам).
6. Relay-only линк: `MediaSession == null` → `MediaNoDirectLink`, слышимости нет,
   UI говорит прямо. Ретрансляция медиа через `core_relay` не делается (relay —
   только конверты).

`MediaStats`: `loss`, `jitterMs`, `rttMs`, `inboundBitrate`, `audioLevel`,
`timestampMs`. Считается из `getStats` раз в 2 с (`statsInterval` peer-слоя).

## 13. Принятые решения (2026-12-10)

Все пункты приняты в рекомендованном варианте. Спецификация —
`docs/Layer-11.md`.

| # | Вопрос | Предложение |
|---|--------|-------------|
| D1 | `MediaTopology.plan` возвращает `Result`? | да, вариант A (правка fake + 1 место в app) |
| D2 | mute/deafen — в presence; heartbeat 45 с; deafen глушит микрофон | принять |
| D3 | `join` проверяет канал/членство через `IGroupState`? | да, только чтение (`Channel.type == 'voice'`, `members`) |
| D4 | новые порты: `MediaSession(s)`, `AudioDevices`, `AutoplayGate` | принять; `PeerLink` не трогать |
| D5 | новый тип сообщения `MediaControl` (11-й) в `core_protocol` для `trackRestart`/смены профиля | да; `CallControl` не использовать для медиа и пометить в документации |
| D6 | `RtcPeerConnection` расширяем треками; flutter API — только после чтения pub-cache | принять |
| D7 | лимит N=6, отказ `MediaCapacityExceeded`, hosted — Layer-13 | принять |
| D8 | битрейты 32/28/24 кбит/с и пороги потерь | принять как стартовые |
| D9 | видео в Layer-11 нет; только аудио | принять |

## 14. Тесты

`core_media` (чистый Dart, без сети):

1. `mesh_topology_test`: лимит 6, детерминированный отсев, `audio=false`,
   `Result`-отказ.
2. `call_service_test`: join → presence с `callId` и `voiceChannelId`; leave →
   `voiceChannelId == null`; mute/deafen публикуются и видны через
   `PresenceServiceImpl`; **ни одной записи в `EventStore`**.
3. `call_capacity_test`: 7-й участник получает `MediaCapacityExceeded`;
   состояние других не меняется.
4. `speaking_detector_test`: синтетические уровни, атака/спад, порог, mute не
   даёт «говорит».
5. `bitrate_adaptation_test`: таблица потерь → `setMaxBitrate` вызовы с
   гистерезисом (fake sender пишет вызовы).
6. `call_recovery_test`: fake `MediaSession`, 4 пира с задержкой/потерями;
   обрыв линка пира B; проверка: `renegotiate` вызван 1 раз, звонок `Active`,
   `join` повторно не вызывался, звук B вернулся.
7. `call_limits_test`: relay-only пир → `MediaNoDirectLink`, звонок жив.

Тест «3–4 пира в симуляторе сети» из задачи закрывается пунктом 6: симуляция
живёт в `FakeMediaSessions` (задержка, потери, обрыв по команде).

Приёмка «4 участника на трёх платформах, mute/deafen у всех» — интеграционный
прогон на устройствах, автоматизируется частично:
`apps/app/integration_test/call_native_test.dart` (Linux + Android эмулятор) и
`tool/test_web_call.sh` (Chrome, 2 вкладки). Матрица 4×3 — ручная, потому что
в CI нет четырёх узлов; строка «bluetooth-маршрут» — только Android-устройство.

## 15. Порядок работ

| Шаг | Содержание | Оценка |
|-----|------------|--------|
| S0 | spike: `addTrack` + повторный offer на живом `WebRtcPeerLink`, 2 узла, data channel не рвётся | 1–2 дн |
| S1 | `core_domain`: порты + `MediaError` + fakes + `Result` в `MediaTopology` | 1–2 дн |
| S2 | `core_peer`: `RtcPeerConnection` треки, sender params, RTP-метрики, `PeerMediaSession` | 2–3 дн |
| S3 | `core_media`: `MeshTopology`, `CallService`, presence-поля, heartbeat | 2–3 дн |
| S4 | адаптация, детектор говорящего, watchdog восстановления | 2 дн |
| S5 | platform: устройства/маршрут/autoplay (по результатам `TODO(verify)`) | 2–4 дн |
| S6 | DI, интеграционные тесты, документы (`DESIGN`, `ADR`, `OPEN_QUESTIONS Q13`, `STATE`) | 2 дн |

Итого ~2 недели одного разработчика без учёта платформенных сюрпризов; S5 —
самый рискованный по срокам.

## 16. Риски

- **Renegotiation на живом PC** (S0): возможен конфликт `_shouldOffer` и
  повторных offer; лечится в `peer_link.dart`, но это чувствительный код с 1200
  строк и историей reconnect.
- **presence без подписи** (`OPEN_QUESTIONS`): mute/deafen можно подделать.
  В Layer-11 принимаем как известный риск ephemeral-шины; подпись —
  отдельная задача.
- **Relay-only пиры** не слышны; без TURN это ограничение продукта, не дефект.
- **flutter_webrtc 1.6.2**: часть аудио-API (маршрут, выбор устройств,
  `setParameters`) может быть не реализована на Linux/Web; каждая такая дырка —
  явный `Err` + `OPEN_QUESTIONS`, не тихий no-op.
- **Замер битрейтов** не делался; таблица §9 — стартовая гипотеза.

## 17. Документы, которые обновим после согласования

- `docs/DESIGN.md` §3 (статус `core_media`), §8 (медиа в peer-слое), §10;
- `docs/ADR.md` §2 (новые порты) и §1 (статус);
- `docs/OPEN_QUESTIONS.md` Q13 — заменить на остаточные пункты;
- `docs/ENVELOPE_ONLY_SIGNING.md` — строка про `core_media`;
- `packages/core_media/DESIGN.md` — детальный design пакета;
- `docs/STATE.md` — 1–3 строки.

## 18. Варианты по D1–D9

Ниже — варианты, из которых выбран полный набор A (см. `docs/Layer-11.md`,
раздел «Зафиксированные решения»). Раздел оставлен как история решения.

### D1. Отказ `MediaTopology.plan`

- **A. `Result<TopologyPlan, MediaTopologyError>`.** Отказ типизирован, решение
  в одном месте. Правки: `FakeMediaTopology`, `core_domain_test`, провайдер в
  `apps/app` (1 место). Минус: меняется контракт порта.
- **B. `TopologyPlan?` (null = отказ).** Меньше новых типов. Минус: причина
  отказа теряется, `null` без кода ошибки, UI не знает, что сказать.
- **C. `plan()` не меняем; лимит проверяет только `CallService`.** Нулевые
  правки порта. Минус: лимит в двух местах, `plan` вернёт план, который нельзя
  исполнить.

**Рекомендую A.** C — если хотим не трогать `core_domain` до Layer-13.

### D2. Где живут mute/deafen

- **1. Поля в `EphemeralChatEvent.presence`: `callId`, `muted`, `deafened`.**
  Один поток, один TTL, видно всем участникам группы. Минус: модель presence
  растёт, `UserPresence` копирует три поля.
- **2. Новый вид события `voiceState`.** Presence остаётся про online/idle/dnd,
  голос — отдельно. Минус: второй TTL и второй таймер, два события на «в
  канале», новый API в `PresenceService`.
- **3. Только `control`-канал, presence несёт лишь `voiceChannelId`.** Меньше
  трафика в presence. Минус: кто не в звонке — не видит muted/deafen (Discord
  показывает); relay-only пир не увидит вообще, у него прямого канала нет.

**Рекомендую 1.** 3 — если presence-трафик важнее видимости.

### D2а. Heartbeat presence во время звонка

- **A. 45 с (TTL/2).** Баланс: не рвётся при одной потере пакета, не шумит.
- **B. 30 с.** Быстрее замечаем уход, втрое больше трафика.
- **C. Нет heartbeat; только явный `leave`.** Минимум трафика. Минус: после
  падения процесса участник висит в канале 90 с, а mute/deafen устаревают.

**Рекомендую A.** C не закрывает известный блокер из `OPEN_QUESTIONS`.

### D2б. Семантика deafen

- **A. Deafen глушит приём и микрофон** (как в Discord). Просто, одно правило.
- **B. Deafen глушит только приём.** Минус: люди думают, что их не слышат, а
  микрофон открыт.
- **C. Настройка, по умолчанию A.** Гибко, но лишний пункт настроек до UI.

**Рекомендую A**, C — когда появится экран настроек.

### D3. Проверка входа в канал

- **A. Через `IGroupState`: канал существует, `type == 'voice'`, локальный
  участник в группе.** Точная проверка, отказ до открытия линков. Минус: ещё
  одна зависимость в конструкторе; тесты дают `FakeGroupState`.
- **B. Только presence и лимит.** Нет зависимости от группы. Минус: можно
  войти в текстовый канал, ошибка всплывёт позже и непонятно.
- **C. Проверяет UI/сервис группы, `CallService` доверяет.** Самый тонкий
  core_media. Минус: прямой вызов сервиса обходит проверку.

**Рекомендую A** с мягким фолбэком: нет состояния группы — проверку типа
пропускаем, лимит всё равно проверяем.

### D4. Порты

- **A. Новые `MediaSessions`/`MediaSession`, `AudioDevices`, `AutoplayGate`;
  `PeerLink` не трогаем.** Минимальная связность, каждый порт тестируется
  отдельно. Минус: 4 файла и экспорт, 3 новых fake.
- **B. `PeerLink.media`.** Меньше типов. Минус: `PeerLink` начинает знать про
  медиа; правим `FakePeerLink`, `FakeTransport`, все реализации.
- **C. Один общий `MediaPort`.** Проще DI. Минус: жирный интерфейс, platform-
  реализации реализуют лишнее, тесты грубее.

**Рекомендую A.**

### D5. Медиа-контроль (перезапуск трека, профиль)

- **A. Новый тип `mediaControl` (11-й) в `core_protocol`, отправка в
  `control`-канал.** Типизировано, общие лимиты, версии и unknown fields уже
  есть. Минус: правки `core_protocol` (тип, сообщение, кодек) и тесты.
- **B. Расширить `CallControlType` значениями 5–8.** Новый тип не нужен.
  Минус: поля не подходят — нет ни профиля, ни битрейта, `callId` обязателен,
  семантика «сигнализация вызова» смешивается с «настройкой трека».
- **C. JSON прямо в `control`-канале внутри `core_media`.** Быстро, без правок
  `core_protocol`. Минус: нарушает правило «wire-форматы живут в
  core_protocol», нет общих лимитов, хуже тестируется.
- **D. Без сообщения:** только ICE restart из peer-слоя и локальная пометка
  «звук недоступен». Минимум кода. Минус: не выполняет пункт «переподключение
  трека» из задачи.

**Рекомендую A.** D — как урезанный объём, если режем слой.

### D6. Где живут треки

- **A. Расширить `RtcPeerConnection`.** Один адаптер к PC, состояние не
  расходится. Минус: правим `test/support/fake_rtc.dart` и все реализации
  интерфейса.
- **B. Отдельный `RtcMediaEndpoint` + `FlutterRtcMediaEndpoint`.** Старые тесты
  не трогаем. Минус: два адаптера на один PC, риск разойтись в состоянии.
- **C. Треки в `platform_*`.** Нет: нарушает слои, ядро начнёт знать про
  платформу.

**Рекомендую A.** B — если правки fakes в `core_peer` нежелательны.

### D7. Лимит участников

- **A. Жёсткий 6 в `CallConfig`, отказ `MediaCapacityExceeded`, hosted —
  Layer-13.** Ровно по задаче.
- **B. Лимит из настроек группы (`group_settings`), по умолчанию 6.** Гибко.
  Минус: настройка и её UI — лишний объём сейчас.
- **C. Лимит по `PeerCapabilities` и аплинку.** Умно. Минус: нет замера,
  поведение непредсказуемо, для Layer-11 слишком рано.

**Рекомендую A**, B — следующим шагом.

### D8. Звук и битрейт

- **A. Таблица по числу участников + адаптация по потерям с гистерезисом.**
  Закрывает пункт 7 задачи.
- **B. Фиксированные 32 кбит/с + FEC, без адаптации.** Меньше кода. Минус: на
  шести пирах это 192 кбит/с аплинка, потери не лечим.
- **C. Только адаптация, без таблицы.** Старт с 32 кбит/с и долгая деградация.
- **D. Таблица без DTX.** Проще отладка, больше трафик в тишине.

**Рекомендую A.**

### D9. Состав медиа

- **A. Только аудио, как в задаче.**
- **B. Аудио и камера сразу.** Минус: это объём Layer-13/16, растянет слой.
- **C. Только аудио, но `MediaTrackKind` enum с запасом на видео.** Дешёвая
  подготовка, без мёртвых методов.

**Рекомендую A**, допустим C (только enum).

### D10. Вне списка: путь медиа-SDP

Выбора почти нет: renegotiation обязана идти по `PeerSignal`, потому что
сигнал относится к тому же `RTCPeerConnection` и уже несёт `session`/`reset` и
glare-логику. Альтернатива (`CallControl` с `callId`) требует второго пути к
тому же соединению и повторной реализации glare. Фиксируем `PeerSignal`.

### Рекомендованный набор

D1 A, D2 1, D2а A, D2б A, D3 A, D4 A, D5 A, D6 A, D7 A, D8 A, D9 A.
Это наибольший объём из вариантов. Урезать можно так:

- экономно по времени: D1 C, D3 C, D5 D, D8 B (теряем часть задачи);
- средний путь: D1 A, D3 B, D5 A, D6 A, D8 A (без проверки канала).
