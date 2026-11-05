# Состояние
## Сделано
- Layer-10: лимит 25 Мпикс в `FlutterThumbnailGenerator` по заголовку до декодирования; тег `slow` (50 МиБ, 1000 sim): `dart test -x slow` 55 с, `-t slow` ≈ 6.5 мин; poll 2026-11-05: лимит принят, CI полный, gossip/anti_entropy не помечаются (OPEN_QUESTIONS).
- core_group: журнал+replay, топопорядок, genesis-дубликаты, лимит журнала, snapshot-валидация, StateRegression, атрибуция ротации, сериализация apply; 69 тестов.
- core_sync↔core_group: SyncEventKind 11–15, поля GroupEvent, GroupEventCodec, GroupSyncBridge; `dart analyze` core_group и core_sync чисто, существующие тесты 69+36 проходят.
- core_relay: R-01…R-15, Ed25519-подпись origin (`nonce`+`originTtl`), отдельный `PeerChannels.relay`/`relayIncoming`, Transport/RelayFrame `src`, MemberRelay origin-only, envelope v3, буфер `incoming`, владение `direct`; R-16…R-27 закрыты; Layer-9: локальные линки из `direct.events` для пересылки без presence получателя, AEAD-приёмка A→C→B; seed `initialLocalNeighbors`, RTT из `PeerLinkStats`, наблюдаемая нагрузка из `RelayMetrics`, freshness не продлевается, локальный линк источника входит в выбор релея; исходящий relay не требует opt-in, opt-in только для forwarding; 64 теста.
- core_domain/core_group/core_storage/app: доверенный genesis и groupId (GroupMetadataStore, GroupLifecycle, `gen` в InviteLink, fail-closed restore/join); G-01/G-02 закрыты, 96+88 тестов. Ревью reviewer+crypto 2026-10-25: G-12…G-20.
- core_sync/core_group: pinGroupRoot+reindex, ForeignGroupRoot, чужой genesis и его потомки не принимаются и не блокируют группу; bridge start/publish fail-closed, параллельный start ждёт валидации; G-12/G-13/G-14 закрыты, 42 теста core_sync (вкл. sim) и 104 core_group. Повторное ревью (reviewer+crypto): блокеров нет, остаточные G-21…G-24.
- G-03…G-08 закрыты: сериализация lifecycle, preflight publish до записи, Ed25519 при restore, invite fail-closed (Q39), autoDispose bridge, payload/envelope consistency; 111 core_group, 43 core_sync, 8 app.
- G-15…G-24 закрыты: подпись метаданных и инвайт-ссылок, pin до genesis, изоляция pending, verify-before-decode, сериализация refresh/publish, лимит и очистка незакреплённых групп; 125 core_group, core_sync group_root/drift зелёные.
- core_relay poll 2026-10-26: load = скорость от source, `linkStats` callback, seed только при создании, окно 10 с, RTT=0 игнорируется.
- core_relay linkStats в DI: `Transport.statsFor` (WebRTC → `linkFor().stats`), `relayLinkStatsProvider` → `RelayTransport.linkStats`; сквозной тест RTT.
- apps/app: `SecureGroupSecretStore` + реестр invite-verifier; `transportProvider`/`relay*` по группе строят `WebRtcTransport` (Nostr+Tracker, тема из `GroupSecret`); `WebRtcTransport` публикует direct-соседей через `NeighborAnnouncer`, тесты зелёные.
- toolchain: melos 8 `run` исполнялся только в корне, а regex терял двойной пробел; `test` переведён на `exec` с `[[:space:]]`, platform_web исключён (web-jobs CI), корневой шаблонный widget_test удалён, apps/app тесты зелёные.
- apps/app: `GroupInviteService` (InviteIssued→подписанная ссылка, join+MemberJoined, pending без genesis) и UI Home/Group (список, create, join, выдача/копирование инвайта); 27 тестов apps/app зелёные.
- Layer-10: `ChatService` (6 видов событий), `PresenceService`, `FileTransferService` (16 КиБ, Merkle, докачка, 2 источника), `ChatNotificationRouter`; in-memory тесты 3 пиров и 50 МиБ, 6/6.
- Layer-10 poll 2026-10-25: E2EE до production distributor; file key в payload; BlobStore+notifications+v8; ingress rate+квота; компакция позже.
- core_sync/app: `SyncPacketTransport`+`PacketSyncLink`, `RelayPacketTransport`, `SyncLinkConnector` (direct↔relay, seed из топологии), `activeTransportProvider`=RelayTransport; close линка/коннектора не закрывает транспорт; 33 app и 48 core_sync тестов.
- apps/app+core_storage: production DI Layer-10 (`DriftBlobStore`, `FileTransferService`, in-app `NotificationService`), schema v8 `blob_transfers`, approval-инвайты (issue/join/approve+UI) и QR/share инвайта; 39 app, 93 core_storage тестов.
- apps/app/core_group: OS-уведомления Android/Linux/Web с in-app fallback; sender-key пакет подписан Ed25519 (groupId/epoch/sender/recipient/keyPackage), `E2eSenderKeyDelivery`+`SenderKeyChannel`, подпись в SecureKeyStore, `signer` опционален (fail-closed); production E2E-канал fail-closed.
- apps/app: foreground-политика OS/in-app (foreground → in-app, background → OS с fallback), lifecycle-трекер в DI, replay активных в `NotificationHost`; 57 тестов app зелёные.
- apps/app: production `ChatService`+`ChatNotificationBridge` (каналы группы и `general`, DND, read-cancel), binding активной группы и экран канала; 66 тестов app.
- core_crypto/core_signaling/core_sync/core_storage: `E2eSessionManager` (X3DH+DR, binding по Ed25519), X3DH-бандл в hello v3, ingress-лимит по автору, per-group квоты `blob_transfers` (schema v9); тесты 4+2+3+2.
- core_group/app: identity-bound X3DH из seed identity, `E2eSenderKeyChannel`+direct/relay адаптер (per-group, per-peer очередь), bundle в presence, app-scope binding, handshake-retry, DI и приём sender keys, явный `groupId` в seed/download; poll: ACK/старые чанки открыты; 73 app тестов.
- core_crypto/app: персист E2E-сессий (`E2eSessionStore`, StateVault+SecureKeyStore, scope identity, ленивый restore, fail-closed запись, удаление повреждённых, `established` при восстановлении); core_crypto 211, app 73.
- Layer-10: `FileTransferService.preview` через `ThumbnailGenerator` (не-изображение/нет генератора → null), `ThumbnailFailed`; 3-peer сценарий чат+50 МиБ с превью, обрывом и докачкой, analyze чисто.
- core_sync review 2026-11-05: envelope до загрузки группы, rootCheck до записи, TTL range/window-запросов, window под бюджетом limit (`review_open_items_test`).
- Layer-10 poll (готовность): Flutter codec в apps/app, проверка хэшей в preview, production-файлы блокированы до file-key/AAD, timeout источников, in-memory приёмка (OPEN_QUESTIONS, DESIGN §10).
- Layer-10 приёмка (layer10_acceptance_test, 7 AC): лимит чата 120/мин, offline при close presence, квота под гонкой (serialized write), превью по maxEdge/maxBytes; core_sync 79 зелёных.
- Layer-10: production `FlutterThumbnailGenerator`+DI, fail-closed проверка хэшей в `preview`, timeout источников (default 30 с); тесты core_sync 64, app 77.
- Layer-10: file-key/AAD: случайный fileKey+thumbnailKey в ChatAttachment (ChatPayload), XChaCha20-Poly1305 чанков, BlobStore хранит шифротекст; core_sync 72, app 77.
- Layer-10 блокеры 2026-11-05 (core_sync): domain separation Merkle (0x00/0x01), `fileId = H(domain‖root‖size‖chunkSize‖chunkCount)`, отказ нехексовых листьев, `seed` через очередь записи; `layer10_blockers_test` 4/4, core_sync 83 зелёных. Poll 2026-11-05: fileId без миграции, seed целиком в очереди, duplicate-квота закрыта как Low (OPEN_QUESTIONS).
- core_sync: `compactChatMarks` (максимум по (hlc,id) на ключ read/reactions), проекция не меняется, замер 2000+2000 событий → 1496+50; guard ingress 240/10 с; 87 тестов.
- core_sync poll 2026-11-05 (ревью): ключ компакции с groupId, rate после dedup/prev, pending в окне, солицитованный обход по groupId/hlc/бюджету 1024, `defaultBlobGroupQuotaBytes` в DI; 8 тестов poll, core_sync зелёные.
## Дальше
- `core_group/app`: ACK доставки sender key и groupId для уже полученных чанков.
- `core_sync`: `_ensureGroup` после проверки конверта, rootCheck перед записью, TTL 60 с и solicited-бюджет window; `review_open_items_test` 6/6, core_sync 101 зелёных. Открыто: квоты по замеру, удаление superseded (/design с tombstones).
## Открытые вопросы
- Legacy GroupState; trusted time (Q36); аутентификация снапшота и fingerprints; ротация GroupSecret при удалении; Q39 (ротация); sender-key G-25…G-35; compaction: сброшенные id и tombstones, длина emoji в ключе (Low).
