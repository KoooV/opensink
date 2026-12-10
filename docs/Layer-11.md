# Layer-11: аудио-звонки

Слой: `core_media` + расширения `core_domain`, `core_peer`, `core_protocol`.
Решения зафиксированы 2026-12-10. Код S1–S4 и web-autoplay написаны;
тесты `core_media` 23/23. S0, platform-устройства и DI звонка открыты
(`OPEN_QUESTIONS` Q13). Дизайн — `docs/Layer-11-design.md`.

## Задача

1. CallService: голосовой канал как комната; join/leave/mute/deafen через
   control-канал и presence (не через лог).
2. MeshTopology (реализация MediaTopology): аудио-треки между всеми, жёсткий
   лимит N (по умолчанию 6), понятный отказ при превышении.
3. Использовать уже существующие RTCPeerConnection: треки добавляются через
   renegotiation, а не отдельные соединения.
4. Настройки аудио: echoCancellation, noiseSuppression, autoGainControl; Opus
   (DTX, FEC), битрейт в зависимости от числа участников.
5. Индикатор говорящего по audio level из getStats.
6. Выбор устройств ввода/вывода; Android: маршрутизация (speaker/earpiece/
   bluetooth), audio focus; Web: разблокировка автовоспроизведения по жесту.
7. Адаптация к сети: снижение битрейта при потерях, переподключение трека.

Тесты: 3–4 пира в симуляторе сети (задержка, потери), проверка, что после обрыва
линка звук восстанавливается без повторного входа.
Приёмка: звонок на 4 участника на всех трёх платформах; mute и deafen работают
у всех.

## Границы

Входит: `core_media` (звонки), порты медиа в `core_domain`, треки и RTP-метрики
в `core_peer`, `mediaControl` в `core_protocol`, устройства и автовоспроизведение
в `platform_*`, DI в `apps/app`.

Не входит: hosted-топология и выборы лидера (Layer-13); демонстрация экрана
(Layer-12); foreground service, разрешения и audio focus (Layer-14); UI
(слой 16); видео в звонке.

## Зафиксированные решения

| # | Решение |
|---|---------|
| D1 | `MediaTopology.plan` возвращает `Result<TopologyPlan, MediaTopologyError>`. Правки: `FakeMediaTopology`, тесты `core_domain`, провайдер в `apps/app`. |
| D2 | `muted`, `deafened`, `callId` — поля `EphemeralChatEvent.presence` и `UserPresence`. Отдельного события `voiceState` нет. Только `control`-канал не используется: статус должен быть виден всей группе. |
| D2а | `CallService` во время звонка публикует presence каждые 45 с (`presenceTtl/2`) и сразу при смене mute/deafen. |
| D2б | Deafen глушит приём и микрофон. `setDeafened(false)` микрофон не возвращает. |
| D3 | `join` проверяет `IGroupState`: канал существует, `type == 'voice'`, локальный участник в группе. Нет состояния группы — проверку типа пропускаем, лимит проверяем всегда. |
| D4 | Новые порты: `MediaSession`/`MediaSessions`, `AudioDevices` (+`AudioRoute`), `AutoplayGate`. `PeerLink` не меняется. |
| D5 | Новый тип `mediaControl` (11-й) в `core_protocol`, отправка в `control`-канал. `CallControl` для медиа не используется. |
| D6 | Треки добавляются в `RtcPeerConnection` (`addMicrophone`, `removeMicrophone`, `remoteAudio`, `RtcAudioSender.setMaxBitrate/setDtx`). `fake_rtc.dart` обновляется. |
| D7 | Лимит 6 в `CallConfig`, отказ `MediaCapacityExceeded`. Лимит из настроек группы — следующим шагом. Hosted — Layer-13. |
| D8 | Таблица битрейтов по числу участников + адаптация по потерям с гистерезисом. DTX включён. |
| D9 | Только аудио. `MediaTrackKind` — enum с одним значением `audio`, без методов под видео. |
| D10 | Медиа-SDP идёт по `PeerSignal` (тот же `RTCPeerConnection`, `session`/`reset`, glare уже реализованы). Второго пути сигнализации нет. |

## Изменения по пакетам

| Пакет | Изменения |
|-------|-----------|
| `core_domain` | `sealed MediaError`; `MediaSession`, `MediaSessions`, `MediaStats`, `AudioProfile`; `AudioDevices`, `AudioRoute`; `AutoplayGate`; поля `callId`/`muted`/`deafened` в presence; `plan` → `Result`; fakes. |
| `core_protocol` | `MessageType.mediaControl`; сообщение `MediaControl` (`callId`, `kind`, `maxBitrateKbps`, `reason`) с кодеком и лимитами. |
| `core_peer` | `RtcAudioSender`, `addMicrophone`/`removeMicrophone`, `remoteAudio`, RTP-метрики в `getStats`; `PeerMediaSession`; `WebRtcTransport.mediaFor(peerId)`. Renegotiation — существующая `_scheduleNegotiation`. |
| `core_media` | `CallService`, `CallState`, `CallConfig`; `MeshTopology`; `AudioProfilePolicy`; `SpeakingDetector`; watchdog восстановления. Чистый Dart. |
| `platform_*` | `AudioDevices`: выбор входа/выхода, hot-plug; Android — маршрут и audio focus; `AutoplayGate` на web. Имена API `flutter_webrtc` — только после чтения исходников в `~/.pub-cache`. |
| `apps/app` | DI: `MeshTopology`, `CallService`, `MediaSessions`, `AudioDevices`, `AutoplayGate`. UI — слой 16. |

## Присутствие

- join/leave — `voiceChannelId` в presence; вход также несёт `callId`.
- mute/deafen — те же presence-события, TTL продлевается heartbeat-ом.
- «говорит» — локально из `getStats`, в presence не пишется.
- `CallService.leave` очищает `voiceChannelId`.
- Ни одного подписанного события и ни одной записи в `EventStore`.

## Лимиты и звук

Лимит: 6 участников, `Err(MediaCapacityExceeded(6))` до открытия линков.
`maxConcurrentLinks = 16` покрывает 15 линков mesh на 6 пирах.

Общие настройки: Opus, mono, 48 кГц, `ptime` 20 мс, DTX, in-band FEC,
echoCancellation/noiseSuppression/autoGainControl включены.

| Участников | Битрейт на пира |
|-----------:|----------------:|
| 2 | 32 кбит/с |
| 3–4 | 28 кбит/с |
| 5–6 | 24 кбит/с |

Адаптация потери за окно 5 с: `<3 %` — цель; `3–8 %` — ×0.75; `8–15 %` — ×0.5
и DTX; `>15 %` — 16 кбит/с. Гистерезис: 2 окна вниз, 3 чистых окна вверх, не
чаще 10 с.

Индикатор говорящего: `audioLevel` из `inbound-rtp`, порог 0.02, атака 100 мс,
спад 300 мс, EMA α = 0.3. Mute берётся из presence, не из уровня.

## Восстановление

1. `disconnected` → `CallReconnecting`; ICE restart делает `peer_link.dart`.
2. Нет входящего RTP 3 с при `connected` → `MediaControl(trackRestart)` этому
   пиру по `control`-каналу.
3. Пир делает `removeMicrophone` + `addMicrophone` и повторное согласование.
4. 10 с без звука → пир «звук недоступен», звонок не закрывается.
5. Relay-only линк: `MediaSession == null` → `MediaNoDirectLink`. Медиа через
   `core_relay` не идёт.
6. Повторный `join` для восстановления не нужен.

## Платформы

| Платформа | Устройства | Маршрут | Autoplay |
|-----------|------------|---------|----------|
| Linux | вход/выход; проверка PipeWire/PulseAudio при старте | нет | нет |
| Android | вход/выход | speaker/earpiece/bluetooth/headset, audio focus | нет |
| Web | вход/выход | нет | `AutoplayGate.unlock()` на первом жесте, иначе `MediaAutoplayBlocked` |

Недоступная возможность — явный `Err` и запись в `OPEN_QUESTIONS`, не тихий
no-op.

## Тесты

`core_media` (чистый Dart, fake-сессии с задержкой, потерями и обрывом):

1. `mesh_topology_test` — лимит 6, детерминированный отсев, `audio=false`,
   `Result`-отказ.
2. `call_service_test` — join/leave через presence, mute/deafen видны через
   `PresenceServiceImpl`, `EventStore` пуст.
3. `call_capacity_test` — 7-й участник получает отказ, остальные не меняются.
4. `speaking_detector_test` — атака/спад/порог, mute не даёт «говорит».
5. `bitrate_adaptation_test` — таблица потерь и гистерезис по вызовам
   `setMaxBitrate`.
6. `call_recovery_test` — 4 пира, обрыв пира B: одно повторное согласование,
   звонок `Active`, звук вернулся без `join`.
7. `call_limits_test` — relay-only пир: `MediaNoDirectLink`, звонок жив.

Интеграция: `apps/app/integration_test/call_native_test.dart` (Linux и
Android-эмулятор), `tool/test_web_call.sh` (Chrome, 2 вкладки).

Приёмка 4 участника × 3 платформы — ручная матрица: в CI нет четырёх узлов, а
bluetooth-маршрут проверяется только на устройстве.

## Порядок работ

| Шаг | Содержание | Оценка |
|-----|------------|--------|
| S0 | spike: `addTrack` и повторный offer на живом `WebRtcPeerLink`, data channels не рвутся | 1–2 дн |
| S1 | `core_domain`: порты, `MediaError`, presence-поля, `Result` в `MediaTopology`, fakes | 1–2 дн |
| S2 | `core_peer`: треки, sender params, RTP-метрики, `PeerMediaSession` | 2–3 дн |
| S3 | `core_media`: `MeshTopology`, `CallService`, heartbeat | 2–3 дн |
| S4 | адаптация, детектор говорящего, watchdog | 2 дн |
| S5 | platform: устройства, маршрут, autoplay | 2–4 дн |
| S6 | DI, интеграционные тесты, документы | 2 дн |

Первый шаг — S0. Без его результата S2 не начинать.

## Связанные документы

- `docs/Layer-11-design.md` — полный дизайн, варианты и риски.
- `docs/DESIGN.md` — общее состояние (§3, §8, §10 обновить после кода).
- `docs/OPEN_QUESTIONS.md` — Q13 заменить остаточными пунктами.
