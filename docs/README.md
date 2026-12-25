# Документация 2PChat

Основной клиент — [clients/flutter](../clients/flutter/README.md) для Windows и Android, ядро — [core-go](../2pchatGO/android/core-go/README.md). Если документ расходится с кодом, верен код.

## Клиент и ядро

- [Сборка, выпуск и устройство клиента](../clients/flutter/README.md)
- [Ядро на Go: пакеты и программы](../2pchatGO/android/core-go/README.md)
- [Из чего собирается приложение для Android](ANDROID_INTEGRATION.md)
- [Библиотеки Android и страницы по 16 КиБ](ANDROID_16KB.md)

## Протоколы и безопасность

- [Протокол сеанса и сообщений](PROTOCOL.md)
- [Протокол групп](GROUP_CHAT_PROTOCOL.md)
- [Передача приглашений в группу и преемник владельца](RELAY_SECURITY.md)
- [Модель угроз поиска собеседника](DISCOVERY_THREAT_MODEL.md)
- [Политика безопасности](../SECURITY.md)
- [Сторонние компоненты](../THIRD_PARTY.md)

## Разработка

- [Правила разработки](../RULES.md)
- [Длительная проверка ядра](../2pchatGO/android/core-go/cmd/soak/README.md)

## История

- [Формат резервной копии профиля прежнего клиента](BACKUP_FORMAT_V2.md): ядро его читает, клиент Flutter пока нет
- Прежний клиент на Kotlin и его документы — в коммите [`3db95294`](https://github.com/Nulliik/2pchat/tree/3db95294407a46007293c8c2611374d0ebb62393/2pchatGO/android)
- [Бриф по восстановлению интерфейса во Flutter](FLUTTER_UI_UX_RESTORATION_BRIEF.md)
