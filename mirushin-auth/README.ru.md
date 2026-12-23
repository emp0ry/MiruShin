# Worker для авторизации MiruShin

[English](README.md) · **Русский** · [日本語](README.ja.md) · [Документация](../docs/README.ru.md)

> Если текст расходится с [английским оригиналом](README.md), верен оригинал.

MiruShin использует Cloudflare Worker для авторизации через OAuth в AniList, MyAnimeList и Shikimori.

Worker позволяет хранить общие учётные данные приложения OAuth вне репозитория Flutter, GitHub Actions и файлов релиза. Он формирует адреса авторизации у провайдеров, обменивает коды на токены, обновляет токены и обслуживает общую страницу обратного вызова Shikimori по адресу `https://auth.emp0ry.com/callback`.

## Маршруты

- `GET /mal/authorize`
- `POST /mal/token`
- `GET /shikimori/authorize`
- `POST /token`
- `GET /callback`

### Соединение для «Смотреть с друзьями»

Для функции «Смотреть с друзьями» Worker помогает установить временное соединение WebRTC. Он передаёт предложение ведущего и ответ гостя, которые недолго хранятся в KV. После подключения видео, адреса потоков, события воспроизведения и права доступа **не проходят через Worker**. Участники обмениваются ими напрямую по каналу данных WebRTC.

- `POST /watch-party/rooms` — создать комнату по предложению ведущего → `{ code }`
- `GET /watch-party/rooms/:code` — получить предложение ведущего
- `POST /watch-party/rooms/:code/answer` — гость сохраняет ответ
- `GET /watch-party/rooms/:code/answer?wait=1` — ведущий ожидает ответ. Возвращает 204, если до истечения времени ожидания никто не подключился
- `DELETE /watch-party/rooms/:code` — устаревший маршрут очистки. В текущих клиентах комнаты удаляются по истечении TTL

Приложение использует ICE без постепенной передачи кандидатов (non-trickle). Каждое устройство немного ждёт, пока кандидаты STUN попадут в SDP, а затем передаются только предложение и ответ. На рабочем домене запросы к старым маршрутам trickle ICE блокируются на границе сети до вызова Worker.

<a id="self-hosting"></a>

## Самостоятельное развёртывание

Выполните команды в `mirushin-auth`. Для локальных тестов используется шаблон из репозитория.
Настройки своего сервера храните в копии, которую Git игнорирует.

```bash
npm ci
cp wrangler.jsonc wrangler.local.jsonc
```

Укажите имя Worker и привяжите свой домен в Cloudflare. В локальном файле задайте адрес обратного вызова и пространство имён KV. Используйте этот файл и при настройке секретов. При регистрации адресов перенаправления замените `auth.example.org` на свой домен. Обновите соответствующие адреса в приложении, `src/index.ts` и `src/tracker-login-page.ts`. Проверьте разрешённые маршруты и ограничения запросов. После настройки выполните `npm run deploy`.

## Подпись приложения и ответ 401

Все маршруты, кроме `OPTIONS` и `GET /callback`, требуют простого подтверждения, что запрос отправлен приложением MiruShin. Без него возвращается `401 Unauthorized` до обращения к KV или провайдеру OAuth.

- Запросы приложения к API передают заголовки `x-mirushin-timestamp` и `x-mirushin-signature`.
- При входе через браузер та же подпись передаётся параметрами `ms_ts` и `ms_sig`.
- Подпись `HMAC-SHA256(secret, unix_timestamp_seconds)` действительна в течение пяти минут.

Это лишь небольшое препятствие для обычных скриптов, поскольку секрет для формирования подписи есть в самом приложении. Такая проверка сама по себе **не защищает квоту вызовов Worker**. Для защиты квоты используются правила Cloudflare, которые срабатывают до запуска Worker.

В Worker встроен тот же секрет проверки, что и в приложении Flutter. Если вы заменяете его с помощью секрета Cloudflare, одновременно измените константу в приложении.

```bash
npx wrangler secret put APP_PROOF_SECRET --config wrangler.local.jsonc
```

## Обратный вызов Shikimori

В Shikimori можно указать только один адрес возврата, поэтому и телефоны, и компьютеры возвращаются на `GET /callback`.

- **Телефон.** Встроенное окно перехватывает переход и читает `code` раньше, чем загрузится страница.
- **Компьютер.** Страница обратного вызова перенаправляет браузер на локальный адрес приложения `http://localhost:28374/?code=…&state=…`. Как и у MAL и AniList, приложение получает код автоматически. На странице также есть поле только для чтения, из которого код при необходимости можно скопировать вручную.

Адрес перенаправления, зарегистрированный в Shikimori, остаётся прежним. На компьютере браузер дополнительно переходит со страницы обратного вызова на localhost. При смене порта одновременно обновите `SHIKIMORI_DESKTOP_CALLBACK` в `src/index.ts` и `AppConstants.shikimoriDesktopCallbackPort` в приложении Flutter.

## Секреты Cloudflare

Установите эти секреты с помощью `wrangler secret put`. Не добавляйте их в `wrangler.local.jsonc`.

```bash
npx wrangler secret put SHIKIMORI_CLIENT_ID --config wrangler.local.jsonc
npx wrangler secret put SHIKIMORI_CLIENT_SECRET --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_ID_DESKTOP --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_ID_MOBILE --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_ID_WEB --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_SECRET_WEB --config wrangler.local.jsonc
```

Если у ваших приложений MAL есть секреты, задайте и их:

```bash
npx wrangler secret put MAL_CLIENT_SECRET_DESKTOP --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_SECRET_MOBILE --config wrangler.local.jsonc
```

## Обычные переменные

В `wrangler.local.jsonc` хранятся только несекретные настройки:

```jsonc
"vars": {
  "SHIKIMORI_REDIRECT_URI": "https://auth.example.org/callback",
  "SHIKIMORI_USER_AGENT": "MiruShin"
}
```

Токены обновления и доступа передаются по TLS. Worker не сохраняет их и не записывает в журнал.

## Пространство имён KV для совместного просмотра

Маршрутам совместного просмотра нужно пространство KV с привязкой `WATCH_PARTY`. Создайте его один раз и вставьте полученный ID в `wrangler.local.jsonc` вместо заглушки:

```bash
npx wrangler kv namespace create WATCH_PARTY --config wrangler.local.jsonc
```

```jsonc
"kv_namespaces": [{ "binding": "WATCH_PARTY", "id": "<paste-id-here>" }]
```

## Адреса перенаправления сервисов

Укажите в приложениях OAuth такие адреса возврата:

- Shikimori: `https://auth.example.org/callback`
- Браузерный клиент AniList: `https://auth.example.org/anilist/callback`
- Приложение MAL для компьютера: `http://localhost:28373/token`
- Приложение MAL для телефона: `app://mirushin/auth`
- Веб-приложение MAL, оно же для браузерных сборок на localhost: `https://auth.example.org/callback`. Зарегистрируйте его в MyAnimeList как клиент типа Web.

Зарегистрируйте браузерный клиент AniList отдельно, чтобы сохранить существующие перенаправления для нативных и настольных приложений. До включения входа через браузер в релизе настройте `ANILIST_CLIENT_ID` и `ANILIST_CLIENT_SECRET` в этом Worker. Проверьте, что правила вашего домена разрешают обратный вызов AniList. Приложение Flutter открывает системный браузер и запрашивает результат с проверочным значением текущего сеанса. AniList использует адрес обратного вызова, зарегистрированный для браузерного клиента. Запрос авторизации не содержит `redirect_uri`, поскольку AniList отклоняет этот параметр при неявной авторизации. Обработчик извлекает токен из фрагмента URL и очищает фрагмент перед отправкой токена на тот же сайт. Worker шифрует токен с помощью секрета клиента перед сохранением в Durable Object. Токен удаляется при получении приложением или по истечении пятиминутного сеанса. Файл cookie связывает обратный вызов с браузером, в котором пользователь начал вход.

Обработчик токенов Shikimori различает отсутствие настроек Worker и ошибки внешнего сервиса. Чтобы определить, где произошёл сбой, используйте указанные клиентом этап, HTTP-статус и идентификатор запроса. Если Worker сообщает о неверных настройках клиента, проверьте зарегистрированный адрес перенаправления, идентификатор клиента и соответствующий секрет.

## Команды

```bash
npm ci
npm test
npm run deploy
```

Если вы запускаете `npm run cf-typegen`, проверяйте `worker-configuration.d.ts` перед коммитом. В файле должны быть только имена и типы привязок. Не включайте в него значения идентификаторов и секретов клиентов OAuth.
