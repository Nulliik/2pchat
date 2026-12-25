# Ядро 2PChat на Go

Сеансы, шифрование, поиск собеседника, файлы и группы. Клиент [clients/flutter](../../../clients/flutter/README.md) собирает ядро вместе с собой и вызывает его через FFI.

## Пакеты

| Пакет | Назначение |
| --- | --- |
| `pkg/engine` | Движок клиента Flutter: профиль, контакты, сеансы, доставка, файлы, группы |
| `pkg/group` | События, состав и ключи эпох групп |
| `pkg/preview` | Каналы, их адреса и поиск; закрытие ключей профиля средствами системы |
| `pkg/session` | Сеанс с собеседником: рукопожатие, подтверждения, повторы |
| `pkg/crypto` | X3DH, Double Ratchet, ключи групп, отпечатки |
| `pkg/transport` | Кадры, соединения, файлы, STUN и UPnP |
| `pkg/discovery` | Трекеры BitTorrent, Mainline DHT, локальная сеть |
| `pkg/contactpresence` | Сервер rendezvous и обращение к нему |
| `pkg/protocol` | Согласование возможностей |
| `pkg/update` | Проверка подписи и установка обновлений |
| `pkg/diagnostics` | Счётчики соединений |
| `pkg/bridge` | Менеджер сеансов прежнего клиента на Kotlin, нужен для `cmd/soak` |

## Программы

| Каталог | Назначение |
| --- | --- |
| `cmd/2pchat-flutter` | Библиотека для клиента Flutter |
| `cmd/2pchat-rendezvous` | Свой сервер rendezvous |
| `cmd/2pchat-release` | Ключ и подпись выпусков |
| `cmd/2pchat-update` | Замена файлов при обновлении на Windows |
| `cmd/engine-bot` | Собеседник без окна для тестов |
| `cmd/soak` | [Длительная проверка](cmd/soak/README.md) менеджера прежнего клиента |
| `cmd/2pcore-cli` | Проверка криптографии из командной строки |

## Проверки

```sh
go build ./...
go test ./...
```

Полный набор, с детектором гонок и анализаторами, — в [go-verify.yml](../../../.github/workflows/go-verify.yml).
