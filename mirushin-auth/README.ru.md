# Worker для авторизации MiruShin

[English](README.md) · **Русский** · [日本語](README.ja.md) · [Документация](../docs/README.ru.md)

> Перевод с английского подготовлен с помощью автоматических средств. [Свериться с оригиналом](README.md)

MiruShin использует Cloudflare Worker для авторизации через OAuth в Google Drive, MyAnimeList и Shikimori.

Worker позволяет хранить общие учётные данные приложения OAuth вне репозитория Flutter, GitHub Actions и файлов релиза. Он формирует адреса авторизации у провайдеров, обменивает коды на токены, обновляет токены и обслуживает общую страницу обратного вызова Shikimori по адресу `https://auth.emp0ry.com/callback`.

## Маршруты

- `GET /mal/authorize`
- `POST /mal/token`
- `GET /shikimori/authorize`
- `POST /token`
- `GET /callback`
- `POST /token` с `provider=google` — обмен и обновление токенов на компьютерах и телевизорах, а также авторизация на устройствах Android TV с ограниченными возможностями ввода.

### Обмен сигналами для Watch with Friends

Для функции «Watch with Friends» Worker помогает установить временное соединение WebRTC. Он передаёт предложение ведущего и ответ гостя, которые недолго хранятся в KV. После подключения видео, адреса потоков, события воспроизведения и права доступа **не проходят через Worker**. Участники обмениваются ими напрямую по каналу данных WebRTC.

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

Укажите имя Worker и привяжите свой домен в Cloudflare. В локальном файле задайте адрес обратного вызова, идентификаторы клиентов Google и пространство имён KV. Используйте этот файл и при настройке секретов. При регистрации адресов перенаправления замените `auth.example.org` на свой домен. Обновите соответствующие адреса в приложении, `src/index.ts` и `src/tracker-login-page.ts`. Проверьте разрешённые маршруты и ограничения запросов. После настройки выполните `npm run deploy`.

## Подтверждение подлинности приложения и защита от ошибок 401

Все маршруты, кроме `OPTIONS` и `GET /callback`, требуют простого подтверждения, что запрос отправлен приложением MiruShin. Без него возвращается `401 Unauthorized` до обращения к KV или провайдеру OAuth.

- Внутренние/API-вызовы отправляют заголовки `x-mirushin-timestamp` и `x-mirushin-signature`.
- Авторизация браузера перенаправляет отправку того же подтверждения, что и параметры запросов `ms_ts` и `ms_sig`.
- Подпись `HMAC-SHA256(secret, unix_timestamp_seconds)` действительна в течение пяти минут.

Это лишь небольшое препятствие для обычных скриптов, поскольку секрет для формирования подписи есть в самом приложении. Такая проверка сама по себе **не защищает квоту вызовов Worker**. Для защиты квоты используются правила Cloudflare, которые срабатывают до запуска Worker.

В Worker встроен тот же секрет проверки, что и в приложении Flutter. Если вы заменяете его с помощью секрета Cloudflare, одновременно измените константу в приложении.

```bash
npx wrangler secret put APP_PROOF_SECRET --config wrangler.local.jsonc
```

## Обратный вызов Shikimori

Shikimori регистрирует один перенаправленный URL-адрес, поэтому как мобильный, так и настольный браузер перенаправляются на `GET /callback`.

- **Мобильный** — встроенный WebView перехватывает перенаправление и считывает `code` до загрузки страницы.
- **Приложение для компьютера** — страница обратного вызова перенаправляет браузер на локальный адрес приложения `http://localhost:28374/?code=…&state=…`. Как и в MAL и AniList, приложение получает код автоматически. На странице также есть поле только для чтения, из которого код при необходимости можно скопировать вручную.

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
npx wrangler secret put GOOGLE_DESKTOP_CLIENT_SECRET --config wrangler.local.jsonc
npx wrangler secret put GOOGLE_WEB_CLIENT_SECRET --config wrangler.local.jsonc
```

Если у ваших приложений MAL есть секреты для клиентов, установите их также:

```bash
npx wrangler secret put MAL_CLIENT_SECRET_DESKTOP --config wrangler.local.jsonc
npx wrangler secret put MAL_CLIENT_SECRET_MOBILE --config wrangler.local.jsonc
```

## Обычные переменные

`wrangler.local.jsonc` намеренно сохраняет только не секретную конфигурацию:

```jsonc
"vars": {
  "SHIKIMORI_REDIRECT_URI": "https://auth.example.org/callback",
  "SHIKIMORI_USER_AGENT": "MiruShin",
  "GOOGLE_DESKTOP_CLIENT_ID": "<public desktop client id>",
  "GOOGLE_WEB_CLIENT_ID": "<public Web client id>"
}
```

Секреты клиентов Google для компьютеров и веб-версии хранятся только в Cloudflare. Worker игнорирует переданные клиентом идентификаторы и секреты, ограничивает доступ к Диску областью `drive.appdata` и принимает только те типы авторизации и адреса перенаправления, которые использует MiruShin. Android TV запускает временный сеанс авторизации веб-клиента и показывает ссылку Google в виде QR-кода. Обработчик `/callback` хранит код авторизации в KV не дольше пяти минут. Прежде чем Worker обменяет код на токен, телевизор должен подтвердить наличие исходного проверочного значения PKCE. Токены обновления и доступа передаются по TLS. Worker не сохраняет их и не записывает в журнал.

## Пространство имён KV для совместного просмотра

Маршруты для группы наблюдения требуют связки пространства имен KV с именем `WATCH_PARTY`. Создайте его один раз и вставьте полученный идентификатор в `wrangler.local.jsonc` (заменив заполнитель):

```bash
npx wrangler kv namespace create WATCH_PARTY --config wrangler.local.jsonc
```

```jsonc
"kv_namespaces": [{ "binding": "WATCH_PARTY", "id": "<paste-id-here>" }]
```

## Адреса перенаправления сервисов

Настройте приложения OAuth с этими перенаправленными URL-адресами:

- Shikimori — `https://auth.example.org/callback`
- Клиент браузера AniList: `https://auth.example.org/anilist/callback`
- Клиент Google Web (веб-браузер и передача QR-кода Android TV): `https://auth.example.org/callback`
- Прототип настольного приложения MAL: `http://localhost:28373/token`
- Мобильное приложение MAL: `app://mirushin/auth`
- Веб-приложение MAL (также используется в версиях браузеров на локальном сервере): `https://auth.example.org/callback`. Зарегистрируйте его как веб-клиент в MyAnimeList.

Зарегистрируйте браузерный клиент AniList отдельно, чтобы сохранить существующие перенаправления для нативных и настольных приложений. До включения входа через браузер в релизе настройте `ANILIST_CLIENT_ID` и `ANILIST_CLIENT_SECRET` в этом Worker. Проверьте, что правила вашего домена разрешают обратный вызов AniList. Приложение Flutter открывает системный браузер и запрашивает результат с проверочным значением текущего сеанса. AniList использует адрес обратного вызова, зарегистрированный для браузерного клиента. Запрос авторизации не содержит `redirect_uri`, поскольку AniList отклоняет этот параметр при неявной авторизации. Обработчик извлекает токен из фрагмента URL и очищает фрагмент перед отправкой токена на тот же сайт. Worker шифрует токен с помощью секрета клиента перед сохранением в Durable Object. Токен удаляется при получении приложением или по истечении пятиминутного сеанса. Файл cookie связывает обратный вызов с браузером, в котором пользователь начал вход.

Обработчик токенов Shikimori различает отсутствие настроек Worker и ошибки внешнего сервиса. Чтобы определить, где произошёл сбой, используйте указанные клиентом этап, HTTP-статус и идентификатор запроса. Если Worker сообщает о неверных настройках клиента, проверьте зарегистрированный адрес перенаправления, идентификатор клиента и соответствующий секрет.

## Команды

```bash
npm ci
npm test
npm run deploy
```

Если вы запускаете `npm run cf-typegen`, проверяйте `worker-configuration.d.ts` перед коммитом. В файле должны быть только имена и типы привязок. Не включайте в него значения идентификаторов и секретов клиентов OAuth.
