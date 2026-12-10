# Открытые вопросы

Список содержит только незакрытые вопросы. Нумерация `Q*` сохранена для совместимости
с design doc-ами пакетов; пропуски означают закрытые вопросы. Индекс `TODO(verify)`
сверяется с кодом скриптом `tool/check_docs_drift.sh`.

## Индекс TODO(verify)

| # | Маркер | Вопрос |
|---|--------|--------|
| TODO-01 | `packages/core_crypto/test/bip39_integrity_test.dart:55` | Q33 |
| TODO-02 | `packages/core_crypto/test/bip39_integrity_test.dart:172` | Q33 |
| TODO-06 | `packages/core_signaling/lib/src/nostr_signaling.dart:31` | Q17 |
| TODO-07 | `packages/core_signaling/lib/src/tracker_signaling.dart:28` | Q17 |
| TODO-08 | `packages/core_storage/test/schema_v3_snapshot.dart:3` | Q26 |
| TODO-09 | `packages/core_sync/lib/src/hlc_validator.dart:17` | Q32 |

## Q2 — Production DI для неподключённых портов

Хранилище, identity, `SyncEngineImpl`, `SignalingChannel` (Nostr + трекеры),
`Transport` (`WebRtcTransport` по группе) и `Relay` (через `RelayTransport` +
`MemberRelay`) подключены к реальным реализациям. Для `PeerLink`,
`MediaTopology` и `ScreenCaptureSource` в `apps/app` пока используются fakes
или заглушки. `BlobStore` (SQLite `blob_transfers`) и in-app `NotificationService`
подключены; OS-уведомления остаются платформенной задачей (poll 2026-10-25:
in-app достаточно для MVP). Остаётся конфигурация STUN/реле/трекеров через
настройки и UI.

## Q7 — Обоснование MAX_SKIP и TTL пропущенных ключей

`maxSkip = 100` и TTL 24 часа выбраны как компромисс; независимого источника
требований нет. Нужно зафиксировать пороги после анализа replay/DoS и профиля
мобильных сетей.

## Q10 — Ротация signed prekey без сервера

TTL SPK (предлагается 7 дней), grace period и распространение новой SPK без
координатора остаются открытыми. Триггер ротации должен определить слой групп.

## Q13 — `core_media`: остаточные пункты Layer-11

Звонки, `MeshTopology`, профиль звука, детектор говорящего и восстановление
реализованы в `core_media`; захват экрана — Layer-12, hosted — Layer-13.
Открыто: S0 (renegotiation `addTrack` на живом линке) не прогнан — в окружении
нет Flutter SDK; имена `flutter_webrtc` в `flutter_rtc.dart` и `Helper` для
устройств/маршрута не сверены с pub-cache; `AudioDevices` и `AutoplayGate`
реализованы только для web (заглушка-жест), выбор устройств и Android-маршрут
ждут проверки API; DI `CallService`/`MediaSessions` в `apps/app` не подключён.

## Q17 — `core_signaling`: публичная инфраструктура и LAN/QR

Реализованы Nostr и WebTorrent-трекеры, пул реле и защищённый кодек. Остаются:

- актуальность и политика публичных реле/трекеров (`TODO(verify)` в
  `nostr_signaling.dart` и `tracker_signaling.dart`);
- совместимость не-SDP поля `sdp` с конкретными публичными трекерами;
- NIP-42 AUTH у части реле;
- LAN/QR реализации `SignalingChannel`;
- реальный браузерный `WebSocket.connect` в CI (сейчас web-тесты используют
  fake-реле).

Детальный backlog — Q35.

## Q20 — Linux-сборка `flutter_secure_storage`

Версия 9.2.4 закреплена, но нужно подтвердить сборку на целевых Linux-дистрибутивах
и соответствие опций плагина README.

## Q21 — Мок `FlutterSecureStorage` в тестах

Плагин не предоставляет интерфейс; тесты используют ручной `implements`. Нужно
проверить, что мок покрывает все публичные члены и не сломается при обновлении.

## Q22 — Android Auto Backup

Нужно зафиксировать точные настройки `AndroidManifest.xml` (`allowBackup`,
`fullBackupContent`, исключения) для `flutter_secure_storage` 9.2.4 и поведение при
восстановлении на новом устройстве с недействительным ключом Keystore.

## Q23 — Linux `integration_test` под `dbus-run-session`

Запуск тестов SecureKeyStore с `dbus-run-session` и запущенным keyring в CI не
проверен.

## Q24 — Проверка libsecret при инициализации

`LinuxSecureKeyStoreImpl.checkDependencies()` делает probe-запись. Нужно
подтвердить, что этого достаточно для определения недоступности Secret Service и
что probe не оставляет побочных эффектов.

## Q25 — Версия SQLite в собранных приложениях

Минимум 3.24.0 проверяется при открытии. Фактическая версия SQLite в Android APK и
Linux bundle не подтверждена; нужно сверить `StorageInfo.sqliteVersion` на целевых
сборках.

## Q26 — `drift_dev` и schema dump

`drift_dev` отсутствует в lock-файле, снимки v3/v5 созданы вручную. Нужно закрепить
совместимую версию, проверить команду schema dump и заменить ручные снимки
сгенерированными.

## Q27 — Durability при потере питания

Native-фабрики используют `foreign_keys = ON`, `journal_mode = WAL`,
`synchronous = FULL`. Это не гарантирует сохранность последнего commit при
отключении питания. Нужно подтвердить поведение для Android/Linux файловых систем и
накопителей.

## Q28 — Источник SQLite в собранных приложениях

`sqlite3_flutter_libs` 0.5.41 поставляет bundled SQLite 3.51.1, но фактически
загруженную библиотеку в Android APK и Linux bundle нужно проверить. Зафиксировать
способ проверки и версию из `StorageInfo`.

## Q29 — Поддержка `sqlite3_flutter_libs` 0.5.41

Пакет помечен upstream как устаревающий. Нужна стратегия поставки bundled SQLite
после обновления `sqlite3`/Flutter без отдельного обновления без проверки native ABI
и `StorageInfo.sqliteVersion`.

## Q30 — `dart2wasm`

Web StorageBackend проверен с dart2js. `sqlite3` считает dart2wasm поддержку
экспериментальной; приложение через dart2wasm не собиралось. Нужно собрать и
прогнать storage contract в целевом Chrome.

## Q31 — Перезагрузка страницы и две вкладки

Chrome-тесты проверяют reopen в той же странице, но не реальный reload приложения и
не две вкладки. Нужен browser/integration runner либо выполнение чек-листа из
`docs/MANUAL_QA.md`.

## Q32 — Дрейф HLC на целевых устройствах

`packages/core_sync/lib/src/hlc_validator.dart:17` содержит `TODO(verify)`:
измерить реальный дрейф часов Android/Linux/Web и уточнить
`maxClockSkewMs = 30 000`. Сейчас отклоняются только будущие HLC, прошлые метки
принимаются для истории.

## Q33 — BIP-39 wordlist и NFKD

`packages/core_crypto/test/bip39_integrity_test.dart:55` требует независимой сверки
SHA-256 эталонного wordlist, строка 172 фиксирует отказ от Unicode-нормализации без
`unorm_dart`. Обе проверки остаются открытыми; не-ASCII passphrase явно отклоняется.

## Q35 — Backlog `core_signaling`

Полные критерии закрытия — в `packages/core_signaling/DESIGN.md` §7–8.

| ID | Задача | Статус | Следующий шаг |
|----|--------|--------|---------------|
| SIG-OPEN-01 | Держатель инвайта без `group_secret` | deferred | Design doc: invite-token и отдельный authorizer; не переиспользовать payload-ключ группы. |
| SIG-OPEN-02 | Публичные Nostr-реле и WebTorrent-трекеры | open | Проверить NIP-11, write/read smoke и политику; закрепить список с датой, добавить override и fallback. |
| SIG-OPEN-03 | NIP-42 AUTH | deferred | Обработать `AUTH`-челлендж, хранить auth-state, ограничить reconnect при отказе. |
| SIG-OPEN-04 | Реальные трекеры и не-SDP `sdp` | accepted-risk | Прогнать `bittorrent-tracker` и публичные трекеры, зафиксировать матрицу `offer`/`answer`/`offer_id`/`to_peer_id`. |
| SIG-OPEN-05 | Реальный браузерный `WebSocket.connect` | open | Поднять локальный WS-сервер и прогнать Chrome-тест с реальным подключением. |
| SIG-OPEN-06 | LAN/QR реализации `SignalingChannel` | deferred | Отдельная задача: discovery и QR-инвайт за тем же интерфейсом. |
| SIG-OPEN-07 | Персистентность replay-кэша | accepted-risk | Оценить угрозу рестарта в пределах clock skew; при необходимости хранить nonces в `core_storage`. |
| SIG-OPEN-08 | Hardening `NostrEphemeralSigner` | open | Скрыть `privateKeyHex`, оставить test-only factory, исключить ключ из `toString`/логов. |

## Q36 — Бэкдейтинг HLC первого события

HLC/timestamp группового события самозаявляемы. `prevId` и неубывающий HLC
закрывают бэкдейтинг для автора с историей, но новый участник (или автор без
предыдущих событий) может указать join раньше истечения инвайта. Watermark на
ingest отсекал бы поздние легитимные события; полное решение — trusted time или
причинный DAG/квитанции. Решение poll (2026-10-24): оставить принятый риск;
проверка опирается на `inviteProof` и срок по HLC события.

## Q39 — Персистентность GroupSecret

Хранилище выбрано: `GroupSecretStore` поверх `SecureKeyStore` (32 байта,
hex-токен в инвайте), реестр `GroupInviteProofVerifier` заполняется при
создании/входе/открытии группы. Остаются политика ротации при удалении
участника, миграция групп без сохранённого секрета (fail-closed). UI выдачи,
approval-заявок и QR инвайта реализован. Режим approval в ссылку не кодируется:
источник истины — подписанный `InviteIssued` (poll 2026-10-25).

## Решения poll 2026-11-05 (допущения и открытые вопросы Layer-10)

- Допущение: все `fileId` пересчитаны (domain separation). Подтверждено: сохранённых Layer-10 данных в production нет.
- Допущение: `seed` сериализуется целиком в очереди записи. Оставляем; поблочная сериализация не вводится.
- Duplicate-квота при гонке `download` (Low): закрыто как Low, исправление не делаем.
- Preview bomb: лимит ставится в `FlutterThumbnailGenerator` (размеры из заголовка до декодирования); интерфейс `core_domain` не меняется. Реализация — отдельная задача.
- Время CI `core_sync`: 50 МиБ-тест и 1000 sim-прогонов выносятся в тег `slow`. Тег — отдельная задача.

## Принятые допущения

- HLC цепочки `prevId` неубывающий; равный HLC соседних событий автора допустим.
- Дубликат `id` с разными телами разрешается детерминированным выбором тела
  внутри группы; для genesis — меньшим валидным телом. События чужих `groupId`
  отбрасываются до дедупликации. Прямой `apply` возвращает `EventIdCollision`,
  контроллер выбирает тело из журнала.
- `core_group` получает из `core_sync` события с проверенным
  `id == SHA-256(canonical body)`; выбор тела не заменяет проверку id.
- Корень группы обязателен: `expectedGroupId` и `genesisEventId` в
  `GroupState.fromEvents` и конструкторе `GroupController`. Доверенный корень
  хранится в `GroupMetadataStore`: create генерирует `groupId` до genesis,
  инвайт несёт `gen`; restore/join при отсутствии или конфликте — fail-closed
  (`apps/app` больше не выбирает genesis по HLC).
- Форк цепочки: `fromEvents` выбирает меньшего HLC-валидного ребёнка;
  `GroupController` хранит журнал и пересчитывает проекцию, поэтому порядок
  доставки и форки сходятся.
- `appliedEventIds`/fingerprints содержат только chain-валидные события;
  снапшот с непустым `appliedEventIds` требует согласованные
  курсоры/fingerprints и иначе отклоняется.
- Журнал `GroupController` ограничен `maxJournalEvents`; конкурентные `apply`
  сериализуются; поздний форк с откатом `keyEpoch` даёт `StateRegression`,
  ротация атрибутируется событию, реально поднявшему эпоху.
- `MemberJoined` требует HMAC `inviteProof`; production-адаптер —
  `GroupInviteProofVerifier` в `apps/app` (SIG-OPEN-01 не переиспользует
  payload-ключ группы).
- `GroupSecret` = членство; отдельный invite-путь отложен (SIG-OPEN-01).
- Метаданные групп v1 без Ed25519-подписи считаются недоверенными: recovery
  удаляет их, группа открывается заново через create/join (G-15).
- Публичные реле/трекеры остаются дефолтом с `TODO(verify)` (SIG-OPEN-02).
- Начальный `neighbors` в hello задаёт caller; `WebRtcTransport` обновляет его
  через `NeighborAnnouncer` по direct-линкам. Граф достижимости строит `core_relay`.
- WebTorrent payload остаётся `opensink:1:base64url` в `sdp` (SIG-OPEN-04).
- Replay-кэш in-memory, TTL 5 минут (SIG-OPEN-07).
- Health-score неподключённого реле — `0.0`.
- Web-тесты используют fake-реле на `package:web_socket/testing.dart` (SIG-OPEN-05).
- E2E-шифрование payload — ответственность вызывающего слоя/`core_crypto`;
  `core_relay` видит только заголовок и непрозрачные байты.
- Дубль при позднем завершении direct-send допустим и поглощается sync-дедупом.
- ACK от релея не вводится; failover и потеря кадра компенсируются sync.
- Presence-анонсы (`neighbors`, `canRelay`, `capacityBytesPerSecond`) передаются
  только в Ed25519-подписанном `SecureSignalingCodec`; `RelayTopology` в DI
  наполняется из `RichSignalingChannel.presence` после проверки подписи (Q37).
- Relay-кадры подписаны Ed25519 origin-ключом над `(src,dst,nonce,originTtl,
  payload)`, идут по отдельному `PeerChannels.relay` и проверяются на каждом
  хопе; `RelayTransport` подписывается на `relayIncoming`. `MemberRelay`
  origin-only. Nonce отсекает replay в пределах seen-окна.
- Production-сборка `RelayTransport` — в `apps/app` DI; opt-in управляет только
  пересылкой чужих кадров. `PeerLink` всё ещё не отдельный production-порт (Q2).

## Решения poll 2026-10-25 (Layer-10 / invitations)

- OS-уведомления подключены на Android/Linux/Web с in-app fallback; foreground показывает только in-app, background — OS с in-app fallback (без дубля).
- Квота `blob_transfers` — общая на устройство (512 МиБ); per-group квота позже.
- QR используется только для invite-URI; LAN/QR signaling (SIG-OPEN-06) отложен.
- Режим approval не входит в `InviteLink`; он выводится из подписанного `InviteIssued`,
  до загрузки истории join остаётся pending.
- Production `ChatService` не включается на отправку до E2E-доставки sender keys; чтение и уведомления разрешены; кэш/карантин `GroupKeyDistributor` готовы, доставка pending/fail-closed.

## Решения poll 2026-10-25 (sender keys)

- Production E2E-канал для sender keys — отдельный design+feature: X3DH/DoubleRatchet
  session manager, хранение сессий и реализация `SenderKeyChannel`.
- X25519 key bundle публикуется в подписанном signaling presence/hello; получатель
  проверяет Ed25519 binding до X3DH.
- Старые `verified`-пакеты без подписи не мигрируют: fail-closed карантин и
  перевыпуск sender key.
- Несовпадение `Signer` и `localUser` — fail-closed с `lastError`; отдельного flow
  перепривязки identity нет.
- Смена Ed25519-ключа подписи/ротация sender keys — после подключения E2E-канала.

## Решения poll 2026-10-25 (foreground-политика)

- `inactive` считается foreground: OS-уведомление не показывается при потере фокуса.
- В background при недоступном OS остаётся in-app fallback; отложенный показ до resume не вводится.
- `NotificationHost` при инициализации проигрывает активные in-app уведомления.
- `ChatNotificationRouter` подключается к production `ChatService`/UI отдельной задачей.
- Двойной `cancel` в in-app (OS-fallback + политика) остаётся: операция идемпотентна.

## Решения poll 2026-10-25 (уведомления чата)

- Канал по умолчанию — `general`; bridge слушает `general` плюс `channelIds` из `GroupState`.
- Production `ChatService` включён только для чтения и уведомлений; отправка из UI и composer — после E2E.
- DND хранится в `chatDndProvider`; UI-переключатель отложен.
- Read marker при открытии канала ставится на последнее известное сообщение.
- `ChannelScreen` остаётся read-only до подключения E2E-канала.

## Решения poll 2026-10-25 (готовность Layer-10: превью и файлы)

| Вопрос | Решение |
|---|---|
| Production `ThumbnailGenerator` | `FlutterThumbnailGenerator` в `apps/app` на `dart:ui.instantiateImageCodec`; `core_domain`/`core_sync` остаются без Flutter; DI подключает генератор в `fileTransferServiceProvider`. |
| Проверка `preview` | Перед генерацией сверять переданные байты с `leafHashes` и `fileId` (fail-closed); текущей проверки size/MIME недостаточно. |
| Шифрование файлов и миниатюр | Production-передача блокируется до реализации `file key` в `ChatPayload` и XChaCha20-Poly1305/AAD по DESIGN §10; in-memory тесты остаются plaintext. |
| Медленные/зависшие источники | В `download` добавить опциональный timeout на запрос к источнику (default 30 с), затем пробовать следующий источник. |
| Приёмка Layer-10 | In-memory сценарий 3 пиров достаточен для core-слоя; реальный WebRTC-транспорт и квоты проверяются отдельными E2E/CI. |

## Решения poll 2026-11-05 (Layer-10: открытые вопросы и допущения)

Вердикт: слой **не готов к production**. Приёмочные тесты (`layer10_acceptance_test.dart`, 7 AC) зелёные, но блокеры ниже открыты.

| Пункт | Вердикт | Рекомендация |
|---|---|---|
| Вложения: `ChatAttachment` без `leafHashes`, получатель не проверяет чанки | Блокер | Листья в отдельный блоб по `fileId`; в событии только `fileId` и ключи. Два файла по 50 МиБ уже превышают `maxSyncEventBytes` (512 КиБ). |
| Presence: нет heartbeat (пропадание через 90 с), нет production-шины, эфемерные события не подписаны | Блокер | Refresh с периодом TTL/2; реальная шина вместо `FakeEphemeralChatBus` (`providers.dart:391`); подпись ephemeral-событий. |
| Merkle: нет domain separation листьев/узлов, `fileId` не связан с `size`/`chunkSize`/`chunkCount`, однолистовой файл 64 Б даёт тот же `fileId`, что двухлистовой (второй прообраз) | Решение до выпуска `fileId` | Префиксы 0x00/0x01; `fileId = H(domain ‖ root ‖ size ‖ chunkSize ‖ chunkCount)`. |
| `hexDecode(leaf) ?? const []`: нехексовый лист даёт `fileId` пустого файла | Medium | Отвергать нехексовые листья в `_validate`, lowercase `^[0-9a-f]{64}$`. |
| `preview` декодирует до проверки размера (decompression bomb) | Medium | Читать размеры из заголовка до декодирования, лимит `w*h` и памяти. |
| `seed()` пишет без `_serialized`; исключение в `_serialized` не перехватывается в `_fetchVerified` | Medium | Обернуть запись `seed` в очередь; `try/catch` с возвратом `false`; таймаут действия в очереди. |
| Дубликат уже сохранённого чанка учитывается в квоте повторно | Low | Пропускать индексы из `receivedChunks` до учёта квоты. |
| Квота: `maxGroupStoreBytes` не подключена в DI (`providers.dart:283`) | Решение | Задать значение и передать в DI. |
| Mentions не проверяются по членству | OK пока | Проверять `memberIds` из `engine.projection(groupId)` в `_validate`. |
| Rate limit: локальный 120/мин (сбрасывается при `autoDispose`), ingress 240/10 с на автора, не-члены обходят лимит ротацией ключей, rate-check стоит до membership | Решение | Единое значение; membership до rate-check; лимит по автору на ingress. |
| `close()` presence: `_closed` ставится после `publish`, при исключении подписка не снимается | Low | `try/finally` с отменой подписки. |
| 50 МиБ-тест (AC4) ~30 с | OK, риск CI | Тег `slow` или явный таймаут. |

Не проверено: `file_chunk_cipher.dart` (nonce, AAD, splicing/truncation) и `chat_codec.dart`. Крипто-ревью смотрело только git diff.
Допущение: ревью `_validate` на `chunkCount`/`size` подтверждено (`file_transfer_impl.dart`, `expectedCount`); утверждение крипто-ревьюера об обратном отклонено.

## Решения poll 2026-11-05 (core_sync: ingress, range, компакция)

Ревью: `reviewer` + `crypto-review` по диффу. Принято и исправлено:
- Компакция маркеров: ключ read/reaction включает `groupId`. Функция вызывается только на событиях после ingest (подпись + членство).
- Порядок pipeline: размер → id → подпись → корень → членство → (pending: rate) → prev → dedup → rate → запись. Окно списывается только у принимаемых событий; дубликат и неверный prev квоту не тратят.
- `unknown`-членство (pending) учитывается в ingress-окне автора.
- Солицитованный обход лимита: только события, у которых `groupId` и `hlc` в диапазоне запроса и канал совпадает, не больше `maxSolicitedEventsPerRequest` (1024) на запрос. Подделанный `requestId` даёт обычный лимит.

Открыто (не закрыто в этом poll):
- ЗАКРЫТО 2026-11-05 (тесты `review_open_items_test`): `_ensureGroup` выполняется до проверки подписи; для чужого `groupId` грузит группу из стора. Нужен вынос envelope/подписи до загрузки группы.
- ЗАКРЫТО 2026-11-05 (тесты `review_open_items_test`): Поздний `_checkRoot` после `store.write`: при смене корня во время await событие уже записано. Перенести rootCheck внутрь pipeline до записи.
- Членство проверяется в момент прихода: событие, принятое до удаления члена с меньшим HLC, расходится с reindex после перезапуска. Нужна проверка по полному таймлайну.
- ЗАКРЫТО 2026-11-05 (тесты `review_open_items_test`): `_rangeRequests` без TTL: молчащий пир держит состояние до `detach`.
- `pending` без per-author/group квоты: FIFO-вытеснение `_trimPending` может выбить легитимные события.
- ЗАКРЫТО 2026-11-05 (тесты `review_open_items_test`): Window-ответы (`WindowRequestFrame`) по-прежнему под ingress-лимитом.
- Квоты 256/512 МиБ — не по замеру; тест квоты проверяет только соотношение констант, отказ покрыт `blob_group_quota_test`.
- `docs/packages/core_sync.md` не обновлён под новый порядок pipeline.

## Решения poll 2026-11-05 (превью и тег slow)

- Лимит 25 Мпикс в `FlutterThumbnailGenerator` принят без замеров; замер памяти на слабом Android — отдельная задача.
- CI (`melos run test`) остаётся полным, включая `slow` (~7 мин); отдельная джоба не вводится.
- `gossip_test` и `anti_entropy_test` быстрые, тегом `slow` не помечаются.
- Заголовок PNG без пикселей отбрасывается декодером (`ThumbnailGenerationFailed`); дополнительная проверка не вводится.
- Лимит пикселей проверяется только в Flutter-тестах `apps/app` (dart:ui); `core_domain` не меняется.

## Poll 2026-11-05 (открытые пункты core_sync: reviewer + crypto-review)

Исправлено (тесты `review_open_items_test` AC6–AC8):
- Range-запрос от сводки пира идёт с бюджетом 0: обход лимита автора только у запросов движка (`requestHistory`, window).
- Открытых range/window-запросов на сессию не больше 64 (`maxOpenRangeRequests`), вытесняется старейший.
- Автор принимается только в lowercase-hex (иначе разные ключи лимита и membership).
- Исправлен комментарий про «монотонные часы»: TTL по `_nowMs` (wall-clock по умолчанию).

Открыто (не закрыто в этом poll):
- Блокер: membership по HLC, который задаёт автор. Удалённый участник подписывает событие с меньшим HLC до `memberRemoved` и остаётся `member`. Нужен `/design` (цепочка `prevId` или ограничение относительно времени приёма).
- Блокер: `_onSummary` вызывает `_ensureGroup` для неизвестного `groupId` и добавляет его в `_groupIds`. Пре-существующее; смена семантики требует согласования с `registerGroup` в app.
- Средний: pin корня во время `store.write` остаётся окном гонки; откат записи невозможен (триггеры запрещают DELETE).
- Средний: `_trimPending` без квоты на автора и группу (sybil вытесняет легитимные pending).
- Средний: `eventById` отдаёт запись без повторной проверки подписи.
- Средний (core_crypto, другой пакет): `hexToBytes` в `hkdf.dart:62` отбрасывает последний символ нечётной строки; подпись `sig+"f"` проходит `verify`. Нужен отдельный фикс и тест на нечётную длину.
- Низкий: TTL на `DateTime.now()`; откат часов продлевает TTL (память ограничена cap 64). Кандидат: `Stopwatch`.
- Низкий: `envelopeVerified` доверяет вызывающему; класс экспортирован. Кандидат: приватный токен.
- Низкий: бюджет списывается до `verifyEnvelope`; мусор съедает бюджет, но не расширяет его.
- Низкий: `_retryPending` может оставить события в pending при параллельном вызове.
- Низкий: порванный doc-комментарий в `ingest_pipeline.dart`.
- Не проверено: квоты 256/512 МиБ и 240/10 с (нужен замер).

## Решения poll 2026-11-05 (ответы владельца: квоты, membership, pending, superseded)

- Квоты 256 МиБ на группу / 512 МиБ на устройство: принять как есть до замера; тест фиксирует только соотношение констант.
- Membership по HLC (блокер из poll 2026-11-05): закрываем новым `/design`; до его принятия риск открыт.
- `_trimPending`: вводится квота на автора (как ingress-окно); реализация отдельной задачей.
- Маркер, который сразу компактится при приёме: возвращается `duplicate` (код: `supersedeChatMarksFor` → `ingest`); покрыто `superseded_compaction_test` AC2.
