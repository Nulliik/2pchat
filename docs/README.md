# Документация 2PChat

Актуализация: 2026-09-05. Описание реализации сверено с локальными исходниками и конфигурацией сборки; внешние статьи и обещания релизной поддержки не использовались как подтверждение состояния кода.

Основной Android-клиент — `2pchatGO/android`. Предыдущее дерево `2PChat android/android` объявлено устаревшим и удалено 2026-09-09; упоминания в исторических отчётах относятся к прежним срезам. Python-код — `messenger/`; каталога `webui/` нет.

Правила разработки описывают требования. ADR могут содержать целевую политику, которая ещё не реализована в CI. Исторические отчёты сохраняют выводы своих проверок; номера строк, счётчики тестов и слова «исправлено» относятся к тому срезу. Они не заменяют повторную проверку текущего кода.

## Руководства и протоколы

- [README.md](../README.md)
- [2PCHAT_TECHNICAL_SPECIFICATION.md](../2PCHAT_TECHNICAL_SPECIFICATION.md)
- [clients/flutter/README.md](../clients/flutter/README.md)
- [messenger/README.md](../messenger/README.md)
- [messenger/ROADMAP.md](../messenger/ROADMAP.md)
- [2pchatGO/android/README.md](../2pchatGO/android/README.md)
- [docs/PROTOCOL.md](../docs/PROTOCOL.md)
- [docs/GROUP_CHAT_PROTOCOL.md](../docs/GROUP_CHAT_PROTOCOL.md)
- [docs/ANDROID_INTEGRATION.md](../docs/ANDROID_INTEGRATION.md)
- [Локальные диагностические отчёты для GitHub](BETA_TELEMETRY_ARCHITECTURE.md)
- [docs/P2P_SIGNAL_ADAPTATION.md](../docs/P2P_SIGNAL_ADAPTATION.md)

## Правила и решения

- [RULES.md](../RULES.md)
- [SECURITY.md](../SECURITY.md)
- [2pchatGO/android/docs/ADR_001_PRIMARY_ANDROID_TREE.md](../2pchatGO/android/docs/ADR_001_PRIMARY_ANDROID_TREE.md)
- [2pchatGO/android/docs/ADR_002_JNI_BRIDGE_SAFETY_CONTRACT.md](../2pchatGO/android/docs/ADR_002_JNI_BRIDGE_SAFETY_CONTRACT.md)
- [2pchatGO/android/docs/ADR_003_TESTING_AND_CI_REPRODUCIBILITY.md](../2pchatGO/android/docs/ADR_003_TESTING_AND_CI_REPRODUCIBILITY.md)

## Планы

- [plans/README.md](../plans/README.md) — живой список технического долга Android

## Совместимые точки входа

- [2pchatGO/android/RULES.md](../2pchatGO/android/RULES.md)
- [2pchatGO/android/SECURITY.md](../2pchatGO/android/SECURITY.md)
- [2pchatGO/android/docs/GROUP_CHAT_PROTOCOL.md](../2pchatGO/android/docs/GROUP_CHAT_PROTOCOL.md)
