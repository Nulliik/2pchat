# Документация 2PChat

Основной клиент — [clients/flutter](../clients/flutter/README.md) для Windows и Android, ядро — [core-go](../2pchatGO/android/core-go/README.md). Если документ расходится с кодом, верен код.

## Клиент и ядро

- [Сборка, выпуск и устройство клиента](../clients/flutter/README.md)
- [Ядро на Go: пакеты и программы](../2pchatGO/android/core-go/README.md)
- [Из чего собирается приложение для Android](ANDROID_INTEGRATION.md)
- [Библиотеки Android и страницы по 16 КиБ](../2pchatGO/android/docs/ANDROID_16KB.md)

## Протоколы и безопасность

- [Протокол сеанса и сообщений](PROTOCOL.md)
- [Протокол групп](GROUP_CHAT_PROTOCOL.md)
- [Передача приглашений в группу и преемник владельца](../2pchatGO/android/docs/RELAY_SECURITY.md)
- [Модель угроз поиска собеседника](../2pchatGO/android/docs/DISCOVERY_THREAT_MODEL.md)
- [Политика безопасности](../SECURITY.md)
- [Сторонние компоненты](../THIRD_PARTY.md)

## Разработка

- [Правила разработки](../RULES.md)
- [Длительная проверка ядра](../2pchatGO/android/core-go/cmd/soak/README.md)

## Прежний клиент на Kotlin

Он больше не развивается, эти документы описывают только его.

- [Сборка](../2pchatGO/android/README.md)
- [Формат резервной копии профиля](../2pchatGO/android/docs/BACKUP_FORMAT_V2.md)
- [Хранение адресов собеседников](../2pchatGO/android/docs/ENDPOINT_RETENTION.md)
- [Диагностический отчёт](BETA_TELEMETRY_ARCHITECTURE.md)
- Решения: [основное дерево Android](../2pchatGO/android/docs/ADR_001_PRIMARY_ANDROID_TREE.md), [мост JNI](../2pchatGO/android/docs/ADR_002_JNI_BRIDGE_SAFETY_CONTRACT.md), [проверки и CI](../2pchatGO/android/docs/ADR_003_TESTING_AND_CI_REPRODUCIBILITY.md), [производительность](../2pchatGO/android/docs/ADR_004_PERFORMANCE_OPTIMIZATION_P0_P2.md)

## История

- [Бриф по восстановлению интерфейса во Flutter](FLUTTER_UI_UX_RESTORATION_BRIEF.md)
