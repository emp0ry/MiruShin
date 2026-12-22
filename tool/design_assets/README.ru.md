# Повторное создание графических ресурсов

[English](README.md) · **Русский** · [日本語](README.ja.md) · [Документация](../../docs/README.ru.md)

> Перевод с английского подготовлен с помощью автоматических средств. [Свериться с оригиналом](README.md)

Результаты работы этих инструментов входят в сборки приложения. Во время работы Flutter не запускает эти скрипты и не скачивает материалы оформления.

Используйте Python 3 с fontTools, Pillow, picosvg и skia-pathops. Для создания подмножеств текстовых шрифтов также требуется утилита HarfBuzz `hb-subset`.

Подготовьте каталог ресурсов со следующими исходными файлами.

- Скачайте указанную ревизию [Twemoji 17.0.3](https://github.com/jdecked/twemoji/tree/b6b55fef1e8636b540a6d016a4729ca8cdf2e60b) в `twemoji/`.
- Скопируйте файлы Unicode 17.0.0 `emoji-data.txt` и `emoji-variation-sequences.txt` из `ucd/emoji/`.
- Скопируйте `Sans/OTC/NotoSansCJK-Regular.ttc` из [Обновление Noto CJK](https://github.com/notofonts/noto-cjk/tree/f8d157532fbfaeda587e826d4cd5b21a49186f7c) в `CJK.ttc`.
- Из [зафиксированной версии Google Fonts](https://github.com/google/fonts/tree/2779d0d2643bb91e2cf370f53b7e6a90db3170c9/ofl) скопируйте M PLUS Rounded 1c Regular, Medium и Bold в `mplusrounded1c/`. Для каждого имени в скрипте сборки текстовых шрифтов скопируйте вариативный шрифт прямого начертания в соответствующий каталог с именем в нижнем регистре. Сохраните копию Noto Sans Symbols 2 Regular под именем `Symbols.ttf`.

Запустите эти команды из корня проекта. Затем отформатируйте сгенерированные исходные файлы Dart и проверьте уведомления о лицензиях шрифтов.

```sh
python3 tool/design_assets/build_twemoji.py /path/to/resources assets/fonts lib/core/widgets/emoji_presentation_data.dart
python3 tool/design_assets/build_typefaces.py /path/to/resources assets/fonts
```

Локальные шрифты Twemoji используют векторные данные COLR/CPAL. Таблицы cmap и GSUB, а также вариационные последовательности Unicode сохраняют исходные символы. Два подмножества шрифта обеспечивают единообразное отображение отдельных графем, когда при подборе резервного шрифта движок игнорирует селектор варианта. Составной резервный шрифт CJK использует общие контуры для одинаковых глифов в разных региональных начертаниях.

Вариативный шрифт Rubik прямого начертания (латиница и кириллица) и его лицензия SIL OFL взяты из коммита MiruShin 3a418ef4f789722a7b08dea513cca21c9b58d68c.

Веб-сборка загружает до первого экрана только основной шрифт. После
`flutter build web` выполните `python3 tool/web_fonts.py build/web`. Остальные
шрифты загрузятся в фоне. `build_web_start.py` пересобирает небольшой набор
знаков для первого экрана.
