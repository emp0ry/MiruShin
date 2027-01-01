# Discord на Android и iOS

> Перевод с английского. [Свериться с оригиналом](discord-mobile.md)

Rich Presence на телефонах работает через официальный [Discord Social SDK](https://docs.discord.com/developers/discord-social-sdk/core-concepts/mobile). Приложение обращается к Discord напрямую, без Cloudflare Worker, Supabase и MiruShin ID. На компьютерах по-прежнему используется связь с локальным приложением Discord, без SDK.

| | Android 7.0+ | iOS 15.1+ |
| - | - | - |
| Без входа | Работает, если приложение Discord установлено и в нём выполнен вход | Discord не поддерживает |
| С аккаунтом Discord | Работает | Работает |

На компьютерах и телефонах показ по умолчанию выключен. MiruShin сохраняет ваш предыдущий выбор. При подключении аккаунта Discord на телефоне показ включается. Изменить настройку можно в разделе «Настройки → Подключения → Discord».

Во время чтения манги Discord показывает название, номер главы, если он известен, текущую страницу и время чтения. Для тайтлов из каталога доступны обложка и кнопка открытия манги в MiruShin. Чтобы скрыть чтение и оставить статус просмотра, выключите **Discord RPC** в настройках читалки.

Если каталог или аддон пометил тайтл как 18+, MiruShin убирает предыдущий статус из Discord и не показывает этот тайтл, даже если вы разрешили его в библиотеке.

Веб-версия не может задать Rich Presence: Discord не даёт странице в браузере официального способа.

## Настройка приложения Discord

Один раз выполните это в [Developer Portal](https://discord.com/developers/applications) для приложения из `AppConstants.discordRpcApplicationId`.

1. Откройте **Discord Social SDK**, заполните форму и примите условия.
2. В разделе **OAuth2** добавьте адрес `discord-1507695411635159110:/authorize/callback`.
3. Там же включите **Public Client**. У MiruShin нет сервера, который хранил бы секрет клиента.
4. В разделе **Discord Social SDK → Downloads** скачайте SDK для C++.

Форку нужно своё приложение. Замените ID в `app_constants.dart`, `ios/Runner/Info.plist` и `android/discord_presence/build.gradle.kts`.

## Сборка с SDK

Положите из архива в `native/discord_presence/sdk/`:

- `discord_partner_sdk.aar`
- `discord_partner_sdk.xcframework`

Git игнорирует эту папку: [условия SDK](https://support-dev.discord.com/hc/en-us/articles/30225844245271-Discord-Social-SDK-Terms) запрещают распространять его отдельно.

Добавьте параметр к обычной сборке:

```bash
flutter build apk --release --split-per-abi --dart-define=MIRUSHIN_DISTRIBUTION=android-independent --dart-define=MIRUSHIN_DISCORD_SDK=true
```

```bash
FLUTTER_XCODE_IPHONEOS_DEPLOYMENT_TARGET=15.1 flutter build ios --release --dart-define=MIRUSHIN_DISTRIBUTION=ios-independent --dart-define=MIRUSHIN_DISCORD_SDK=true
```

Если вы переключили параметр для iOS, после первой сборки выполните `pod install` в папке `ios`. Сборка без параметра не содержит код SDK и скрывает настройки Discord на телефонах.

## Официальные сборки

Сборки для Android и iOS на GitHub включают SDK. [Действие discord-sdk](../.github/actions/discord-sdk/action.yml) берёт его из закрытого репозитория `MiruShin-Discord-SDK` с ключом только для чтения из секрета `DISCORD_SDK_DEPLOY_KEY` и проверяет SHA-256. Форк без ключа собирается без Discord на телефонах.

Чтобы обновить SDK, упакуйте `discord_partner_sdk.aar`, `discord_partner_sdk.xcframework` и `License-Notices.txt` в один ZIP-файл и добавьте его в закрытый репозиторий. Затем измените имя файла и контрольную сумму в действии и скопируйте уведомления в `assets/licenses/Discord-Social-SDK.txt`.

## Лицензия

MiruShin распространяется по GPL-3.0, а SDK закрытый. [Дополнительное разрешение](../LICENSE-EXCEPTIONS.md) по разделу 7 GPL позволяет распространять сборки, где они соединены. Для самого SDK действуют его условия.

## Код

- `native/discord_presence/discord_presence.cpp`: общий клиент для обеих систем.
- `native/discord_presence/ios` и `android/discord_presence` связывают его с Flutter через канал `mirushin/discord`.
- `DiscordRpcService` выбирает связь с компьютером или SDK. `DiscordActivity` описывает активность для обоих вариантов.

## MiruShin ID

Вход в Discord можно переносить между телефонами в [зашифрованных подключениях](mirushin-id-operations.ru.md). Это необязательно и не участвует в работе Rich Presence.
