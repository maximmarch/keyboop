# Сборка Keyboop на macOS

Понадобятся Git, CMake, Xcode с SDK, содержащим FoundationModels, и Python 3. Для arm64 приложение поддерживает macOS 14 и новее, для Intel — macOS 13 и новее. Для сборки приложения веса GigaAM не требуются. Для проверки диктовки выберите модель в **Настройки → Модели**. Keyboop может использовать прежнюю установку или установить совместимый пакет отдельно от бандла.

## Подготовка на новом Mac

Из корня репозитория выполните:

```bash
bash script/prepare-build-deps.sh
KEYBOOP_BUILD_FRESH=1 KEYBOOP_SIGN_ID=- bash build-app.sh
```

Первый скрипт берёт закреплённую ревизию transcribe.cpp, собирает статические библиотеки и проверяет архив Sparkle по SHA-256 из манифеста его издателя. Повторный запуск использует ту же ревизию. Если в `vendor/transcribe.cpp` уже есть другая ветка или правки, скрипт сообщает о несовпадении и сохраняет их. Для проверки уже подготовленных библиотек без сети выполните `bash script/prepare-build-deps.sh --check`.

| Компонент | Зафиксированный источник | Архитектуры |
|---|---|---|
| transcribe.cpp 0.4.2 | `adfc50210a3f026a655a3e19937d90ef2bf0728c`, включая встроенный ggml | arm64 с Metal, опционально x86_64 на CPU |
| Sparkle 2.10.1 | `Sparkle-for-Swift-Package-Manager.zip`, SHA-256 `4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a` | Universal |
| llama.cpp b11490 | Архивы релиза и SHA-256 для каждой архитектуры в [package-llama.sh](../tools/package-llama.sh) | arm64 и опциональный x86_64 helper |
| ONNX Runtime 1.22.1 | Universal-архив и SHA-256 в [package-sage.sh](../tools/package-sage.sh) | arm64 или Universal |

Для универсальной сборки передайте `KEYBOOP_UNIVERSAL=1` **обеим** командам. Для проверки Intel требуется соответствующий Mac. При первом запуске упаковщик догружает архивы llama.cpp и ONNX Runtime. Эти архивы можно заранее положить в каталоги кеша из соответствующих скриптов.

## Локальная установка

Свежая сборка печатает точный путь к приложению. Чтобы установить dev-копию в `/Applications/Keyboop Dev.app`, используйте `bash install-local.sh`. Готовый бандл предварительно проверяется на целевом томе. Установщик выполняет атомарную замену с возможностью отката. Рабочая production-копия использует путь `/Applications/Keyboop.app`.

## Сборка для распространения и обновления

Релизная сборка требует сертификат Developer ID Application в связке ключей. После сборки скрипт проверяет тип сертификата, которым подписан бандл. Нотаризация и прикрепление билета выполняются отдельно перед распространением.

```bash
KEYBOOP_RELEASE=1 KEYBOOP_SIGN_ID="Developer ID Application: ВАШ ИЗДАТЕЛЬ (TEAM_ID)" bash build-app.sh
```

По умолчанию фид отсутствует. Команда проверки обновлений открывает GitHub Releases. Чтобы включить Sparkle в релизе, дополнительно задайте `KEYBOOP_FEED_URL` с HTTPS-адресом своего appcast и `KEYBOOP_PUBLIC_ED_KEY` с соответствующим публичным ключом Ed25519 Sparkle в Base64. Для подписи appcast и архива обновления используйте закрытый ключ издателя в его окружении выпуска. Проверка структуры ключа при сборке подтверждает формат. Перед публикацией проверьте пару реально подписанных версий N → N+1 с тестовым фидом, включая отказ при неверной подписи.

## Проверка готового бандла

```bash
./script/check-app-bundle.sh /path/to/Keyboop.app arm64
./script/test-check-app-bundle.sh /path/to/Keyboop.app
./Tests/SageNative/run.sh /path/to/Keyboop.app/Contents/Helpers/sage/KeyboopSage
```

Для универсального бандла в первой команде укажите `universal`. Команды текущих регрессионных тестов перечислены в [workflow](../.github/workflows/macos-core.yml); для измерения качества предиктивного ввода есть [отдельное руководство](../Tests/PredictionEval/README.md).

[Главная](../README.md)
