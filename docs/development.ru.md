# Разработка MiruShin

[English](development.md) · **Русский** · [日本語](development.ja.md) · [Документация](README.ru.md)

## Требования

- Flutter на стабильном канале. В CI для Android закреплена версия 3.47.9 для текущих Gradle и AGP.
- Dart SDK, совместимый с `sdk: ^3.11.4`

## Локальный запуск

```bash
git clone https://github.com/emp0ry/MiruShin.git
cd MiruShin
flutter pub get --enforce-lockfile
cp -n .env.example .env
dart run build_runner build
flutter run
```

До генерации кода задайте публичные настройки поставщиков в `.env`. Личные учётные данные храните в настройках приложения. Для запуска на конкретной платформе используйте `flutter run -d macos`, `-d windows`, `-d linux` или `-d android`.

О выборе профиля выпуска и настройке публичного клиента см. раздел [Распространение и проверка возраста](distribution-readiness.ru.md).

## Настройки клиента AniList по умолчанию

- Мобильный клиент — ID `40342`, адрес возврата `app://mirushin/auth`
- Настольный клиент — ID `40343`, адрес возврата `http://localhost:28372/`

На мобильных устройствах ответ OAuth принимает встроенный WebView, на компьютере MiruShin ожидает его на localhost.

У стандартных клиентов AniList общая очередь запросов с резервом по лимиту за скользящий интервал. Время ожидания задаёт сервер (`Retry-After` / `X-RateLimit-Reset`). При обновлении кэша повторно используются уже полученные настройки текущего аккаунта. Снимок главного экрана актуален пять минут. При фоновом обновлении библиотеки сохраняются видимый список и положение прокрутки.

## Авторизация MyAnimeList и Shikimori через OAuth

По умолчанию вход в MyAnimeList и Shikimori проходит через Cloudflare Worker из [`mirushin-auth`](../mirushin-auth/README.ru.md). Тот же Worker помогает установить кратковременное соединение WebRTC для Watch with Friends. Общие учётные данные приложения OAuth хранятся в секретах Cloudflare и не попадают в репозиторий или сборки Flutter.

Для своего сервера настройте домен, адреса перенаправления, пространство имён KV и секреты по [инструкции для Worker](../mirushin-auth/README.ru.md#self-hosting).

## Структура проекта

```text
lib/
  app/        # app shell, routing, theme, localization
  core/       # shared infrastructure, constants, widgets, cache, utilities
  features/   # domain-focused feature modules
  shared/     # app-wide models and shared data structures
```

Маршруты ссылок на приложение и регистрация на разных платформах описаны в [`docs/DEEP_LINKS.md`](DEEP_LINKS.ru.md).

## Технологии

Flutter · Riverpod · GoRouter · Dio · media_kit (mpv) & FVP · WebView Flutter · Flutter Secure Storage

## Аддоны

Движок Universal Addon Engine поддерживает установленные пользователем манифесты, совместимые со Stremio, и ресурсы MiruShin Extended. В независимых нативных сборках можно включить модули Legacy JS. В [Legacy Web](../legacy-web-worker/README.ru.md) совместимые модули работают в изолированной среде браузера и используют ваш собственный Cloudflare Worker. Доступные ресурсы и возможности воспроизведения зависят от аддона, платформы и редакции приложения. [Руководство разработчика Universal Addon Engine](addon-engine/README.ru.md)

Фоны для галереи в карточке тайтла предоставляет [Fanart.tv](https://fanart.tv/). Разработчики могут задать зарегистрированный ключ проекта через `FANART_TV_PUBLIC_API_KEY`. Чтобы раньше получать новые изображения, пользователь может добавить личный ключ Fanart.tv в настройках подключений API.

## Варианты распространения

В MiruShin можно подключать аккаунты трекеров и устанавливать свои источники. Аддоны, совместимые со Stremio и MiruShin Extended, используют фиксированный набор функций приложения. В поддерживаемых независимых сборках Legacy JS с согласия пользователя выполняет загруженные скрипты. В официальной веб-версии используются изолированная среда QuickJS и личный Worker. Экспериментальные сборки для магазинов сохраняют обычное воспроизведение, метаданные и локальную библиотеку. Возможности и требования по каналам приведены в таблице. [Готовность к распространению](distribution-readiness.ru.md)

## Сайт проекта

[Сайт проекта](https://mirushin.emp0ry.com/) также доступен по адресу [emp0ry.com/MiruShin/](https://emp0ry.com/MiruShin/). Исходники и публикация сайта находятся в закрытом проекте emp0ry.com. При выпуске нативных приложений обновляются ссылки на загрузку и лента iOS. Веб-версия публикуется отдельно по пути `/app/`.
