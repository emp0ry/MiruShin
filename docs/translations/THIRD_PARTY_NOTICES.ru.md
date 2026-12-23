# Уведомления о сторонних компонентах

[English](../../THIRD_PARTY_NOTICES.md) · **Русский** · [日本語](THIRD_PARTY_NOTICES.ja.md) · [Документация](../README.ru.md)

> Если текст расходится с [английским оригиналом](../../THIRD_PARTY_NOTICES.md), верен оригинал.

MiruShin распространяется по лицензии [GPL-3.0](../../LICENSE) с [дополнительным разрешением](../../LICENSE-EXCEPTIONS.md) для Discord Social SDK. Сборки для Android и iOS с этим SDK содержат также [его уведомления об открытом коде](../../assets/licenses/Discord-Social-SDK.txt). Зависимости Flutter перечислены в [pubspec.lock](../../pubspec.lock), зависимости Workers указаны в их файлах фиксации npm. При распространении сборки сохраняйте уведомления о зависимостях и лицензии на включённые ресурсы.

Клиент MiruShin ID использует [Supabase Dart SDK](https://github.com/supabase/supabase-flutter) под лицензией MIT. Облачный сервис работает отдельно в соответствии с [условиями Supabase](https://supabase.com/terms). Необязательная проверка в браузере использует [Cloudflare Turnstile](https://developers.cloudflare.com/turnstile/), если оператор её настроил. На вход через Google и Apple действуют условия этих компаний.

Сторонние метаданные и изображения принадлежат сервисам или правообладателям. Для TMDB, AniList, MyAnimeList и Shikimori действуют их условия API и требования к оформлению. Аддоны распространяют их авторы, у аддонов могут быть свои лицензии.

Этот документ дополняет уведомления из самих зависимостей и ресурсов. Перед выпуском проверьте точный состав каждого пакета.

## Шрифты и элементы управления

В приложение входит [Rubik](../../assets/fonts/licenses/Rubik-OFL.txt) под лицензией SIL Open Font License. Уведомления региональных, японских шрифтов и эмодзи лежат в [assets/fonts/licenses](../../assets/fonts/licenses).

## Legacy Web

В изолированную среду браузера входят [QuickJS](https://bellard.org/quickjs/) и [quickjs-emscripten](https://github.com/justjake/quickjs-emscripten) под лицензией MIT. Сборка копирует полные уведомления движка и привязок в [веб-версию](https://mirushin.emp0ry.com/app/legacy-web/LICENSE.txt).
